/* SPU MP3 decode bench.
 *
 * Decodes whole MP3 frames with dr_mp3's decoder core
 * (drmp3dec_decode_frame, the same code the game runs on the PPU today) and
 * streams the s16 stereo PCM back to main memory through an MFC ring.
 *
 * Protocol (see ../README.md):
 *   PPU -> SPU   arg0 = EA of the BenchParams block (DMAd in at start)
 *   SPU -> PPU   event port BENCH_SPUP_EVENT_EXIT when the job is done
 *
 * Everything the decoder touches lives in the local store: bitstream
 * staging, PCM staging and the decoder state are static arrays, so there is
 * no malloc and no libc beyond the compiler's own memcpy/memset.
 */

#include <spu_intrinsics.h>
#include <spu_mfcio.h>
#include <sys/spu_thread.h>
#include <sys/spu_event.h>
#include <stddef.h>

#include "bench.h"
#include "dr_mp3.h"

/* DMA tags: 0 = bitstream in, 1 = PCM out, 2 = control/params. */
#define TAG_IN 0
#define TAG_OUT 1
#define TAG_CTL 2

#define IN_BYTES 32768u     /* local bitstream staging */
#define OUT_SAMPLES 8192u   /* local PCM staging, s16 samples */

/* dr_mp3 needs a whole frame contiguous; free-format frames top out at
 * 2304 bytes, so refill whenever less than that is left. */
#define FRAME_MAX 2304u

static uint8_t s_in[IN_BYTES] __attribute__((aligned(128)));
static int16_t s_out[OUT_SAMPLES] __attribute__((aligned(128)));
static BenchCtl s_ctl __attribute__((aligned(128)));
static BenchParams s_params __attribute__((aligned(128)));
static drmp3dec s_dec __attribute__((aligned(16)));
static drmp3dec_frame_info s_info __attribute__((aligned(16)));

static void wait_tag(uint32_t tag)
{
    mfc_write_tag_mask(1u << tag);
    while (!mfc_read_tag_status_all())
        ;
}

/* Copies `samples` s16 samples into the main-memory PCM ring, splitting at
 * the wrap point. Chunks are capped at 16 KB; both ends stay 16-byte
 * aligned because the staging buffer and the ring are. */
static void push_out(uint64_t ring_ea, uint32_t ring_size, uint32_t *head,
                     const int16_t *pcm, uint32_t samples)
{
    uint32_t bytes = samples * 2u;
    uint32_t pos = *head % ring_size;
    const uint8_t *src = (const uint8_t *)pcm;

    s_ctl.samples_decoded += samples;
    while (bytes > 0)
    {
        uint32_t chunk = bytes;
        /* The bench compares the PCM after the SPU finishes, so the output
         * area fills linearly instead of wrapping; once it is full the
         * decoder keeps running so the cycle numbers still cover the whole
         * track. */
        if (chunk > ring_size - pos)
            chunk = ring_size - pos;
        if (chunk > 16384u)
            chunk = 16384u;
        if (*head + chunk > ring_size)
            return;
        mfc_put((void *)src, ring_ea + pos, chunk, TAG_OUT, 0, 0);
        wait_tag(TAG_OUT);
        bytes -= chunk;
        src += chunk;
        pos = (pos + chunk) % ring_size;
        *head += chunk;
        s_ctl.pcm_samples += chunk / 2u;
    }
}

/* Pull more bitstream into the staging window, starting at ring offset
 * `from` and appending at s_in[at]. Returns the number of bytes fetched. */
static uint32_t fetch_in(uint32_t from, uint32_t at, uint32_t want)
{
    uint32_t pos = from % s_params.in_size;
    uint32_t chunk = s_params.in_size - pos;
    if (chunk > want)
        chunk = want;
    if (chunk > IN_BYTES - at)
        chunk = IN_BYTES - at;
    if (chunk == 0)
        return 0;
    mfc_get(s_in + at, s_params.in_ea + pos, chunk, TAG_IN, 0, 0);
    wait_tag(TAG_IN);
    return chunk;
}

static void ctl_push(uint64_t ctl_ea)
{
    mfc_put(&s_ctl, ctl_ea, sizeof(s_ctl), TAG_CTL, 0, 0);
    wait_tag(TAG_CTL);
}

int main(uint64_t params_ea, uint64_t arg1, uint64_t arg2, uint64_t arg3)
{
    uint32_t consumed = 0;    /* bitstream bytes handed to the decoder */
    uint32_t rd = 0;          /* read offset inside s_in */
    uint32_t wr = 0;          /* write offset inside s_in */
    uint32_t out_head = 0;    /* PCM ring bytes written */
    uint64_t cycles_total = 0;
    uint64_t cycles_decode = 0;
    uint64_t cycles_max = 0;

    (void)arg1; (void)arg2; (void)arg3;

    /* First action of the thread: prove the entry point was reached before
     * any bitstream transfer can hang. */
    {
        uint32_t alive = BENCH_ALIVE;
        mfc_put(&alive, params_ea + offsetof(BenchParams, alive),
                sizeof(alive), TAG_CTL, 0, 0);
        wait_tag(TAG_CTL);
    }

    mfc_get(&s_params, params_ea, sizeof(s_params), TAG_CTL, 0, 0);
    wait_tag(TAG_CTL);

    s_ctl.magic = BENCH_CTL_MAGIC;
    s_ctl.status = 0;
    s_ctl.frames_done = 0;
    s_ctl.frames_bad = 0;
    s_ctl.samples_per_frame = 0;
    s_ctl.cycles_total = 0;
    s_ctl.cycles_decode = 0;
    s_ctl.cycles_max_frame = 0;
    s_ctl.bytes_consumed = 0;
    s_ctl.pcm_samples = 0;
    s_ctl.samples_decoded = 0;
    s_ctl.stage = 1;
    ctl_push(s_params.ctl_ea);      /* params fetched, decoder initialised */

    drmp3dec_init(&s_dec);

    for (;;)
    {
        uint32_t avail;
        uint32_t t_begin, t_dec_end, t_loop_end;
        int decoded;      /* samples per channel, 0 on error */
        uint32_t frame_bytes;
        uint32_t spf, channels;

        /* Keep at least one maximum-size frame staged. */
        if (wr - rd < FRAME_MAX && consumed + (wr - rd) < s_params.in_bytes)
        {
            uint32_t want = s_params.in_bytes - consumed - (wr - rd);
            if (want > IN_BYTES - wr)
                want = IN_BYTES - wr;
            wr += fetch_in(consumed + (wr - rd), wr, want);
        }
        /* Compact when the read offset walks far enough to matter. */
        if (rd > IN_BYTES / 2)
        {
            uint32_t i, keep = wr - rd;
            for (i = 0; i < keep; i++)
                s_in[i] = s_in[rd + i];
            rd = 0;
            wr = keep;
        }

        avail = wr - rd;
        if (avail == 0)
            break; /* upstream exhausted */

        t_begin = spu_read_decrementer();
        decoded = drmp3dec_decode_frame(&s_dec, s_in + rd, (int)avail,
                                        s_out, &s_info);
        t_dec_end = spu_read_decrementer();

        /* dr_mp3 returns samples per channel (0 on error) and reports the
         * bitstream bytes it consumed in info.frame_bytes. */
        frame_bytes = (uint32_t)s_info.frame_bytes;
        if (decoded <= 0 || frame_bytes == 0 || frame_bytes > avail)
        {
            /* Empty/corrupt frame, or a frame larger than the window. */
            s_ctl.frames_bad++;
            break;
        }

        channels = (uint32_t)s_info.channels;
        spf = (uint32_t)decoded;
        if (s_ctl.samples_per_frame == 0)
            s_ctl.samples_per_frame = spf;

        push_out(s_params.out_ea, s_params.out_size, &out_head, s_out,
                 spf * channels);

        rd += frame_bytes;
        consumed += frame_bytes;

        t_loop_end = spu_read_decrementer();
        cycles_decode += (uint32_t)(t_begin - t_dec_end);
        cycles_total += (uint32_t)(t_begin - t_loop_end);
        if ((uint32_t)(t_begin - t_dec_end) > cycles_max)
            cycles_max = (uint32_t)(t_begin - t_dec_end);

        s_ctl.frames_done++;
        s_ctl.bytes_consumed = consumed;
        if ((s_ctl.frames_done & 255u) == 0)
        {
            s_ctl.stage = 2;
            ctl_push(s_params.ctl_ea);   /* progress heartbeat */
        }
    }

    s_ctl.stage = 3;
    s_ctl.cycles_total = cycles_total;
    s_ctl.cycles_decode = cycles_decode;
    s_ctl.cycles_max_frame = cycles_max;
    /* A trailing ID3 tag makes the final dr_mp3 call return 0; only a run
     * that decoded nothing at all counts as a decoder failure. */
    s_ctl.status = s_ctl.frames_done > 0 ? 1u : 2u;

    mfc_put(&s_ctl, s_params.ctl_ea, sizeof(s_ctl), TAG_CTL, 0, 0);
    wait_tag(TAG_CTL);
    spu_thread_send_event(BENCH_SPUP_EVENT_EXIT,
                          (uint32_t)(s_ctl.frames_done & 0xFFFFFFu), 0);

    spu_thread_exit(0);
    return 0;
}
