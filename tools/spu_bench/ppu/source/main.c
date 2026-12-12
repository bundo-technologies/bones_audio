/* PPU driver for the SPU MP3 decode bench.
 *
 * Loads the decoder ELF, hands it a real MP3 from the game's extracted
 * music, collects the PCM the SPU produced, then decodes the same file on
 * the PPU with dr_mp3 as the reference and compares sample by sample.
 *
 * The PPU side links only -llv2 (sysSpu*, sysEventQueue*); dr_mp3 is
 * compiled in too, which is what makes the reference decode possible
 * without libminiaudio.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <math.h>
#include <malloc.h>

#include <sys/spu.h>
#include <sys/event_queue.h>
#include <lv2/systime.h>
#include <sys/tty.h>
#include <lv2/sysfs.h>

#include "bench.h"
#include "spu_bin.h"     /* bin2s output for data/spu.bin */
#include "music_mp3.h"  /* bin2s output for data/music.mp3 */
#include "dr_mp3.h"

#define SPUP BENCH_SPUP_EVENT_EXIT

/* Bumped whenever the reporting path changes, so a log can be tied to a
 * binary even when the tty stream is lost. */
#define BENCH_TAG "v3:bisect"

#define MARK_PATH "/dev_hdd0/tmp/spu_bench_mark.txt"

/* Boot bisect marker. Writes through the raw lv2 tty syscall and appends to
 * a file with the raw sysfs calls, opening per call, so nothing depends on
 * newlib buffering and a marker cannot be lost by an abnormal exit. */
static void mark(const char *text)
{
    u32 written = 0;
    s32 fd = -1;
    u64 fwritten = 0;
    size_t len = strlen(text);

    sysTtyWrite(2, text, (u32)len, &written);
    if (sysFsOpen(MARK_PATH, SYS_O_WRONLY | SYS_O_CREAT | SYS_O_APPEND,
                  &fd, NULL, 0) == 0)
    {
        sysFsWrite(fd, text, (u64)len, &fwritten);
        sysFsClose(fd);
    }
}

#define MARK(tag) do { mark("MARK " tag "\n"); } while (0)

/* Append one line to the same marker file, for diagnostics that are too
 * dynamic for a static MARK tag. */
static void file_line(const char *text)
{
    s32 fd = -1;
    u64 written = 0;
    size_t len = strlen(text);
    if (sysFsOpen(MARK_PATH, SYS_O_WRONLY | SYS_O_CREAT | SYS_O_APPEND,
                  &fd, NULL, 0) == 0)
    {
        sysFsWrite(fd, text, (u64)len, &written);
        sysFsClose(fd);
    }
}

/* Results go to the tty AND to a file. RPCS3 boots a .self with no argv and
 * can tear the process down before newlib flushes a buffered stdout, so the
 * file is written unbuffered line by line and is the authoritative record. */
static FILE *g_report;

/* MFC writes bypass the PPU cache, so the control block must be invalidated
 * before it is read after a timeout. */
static void cache_invalidate(const void *addr, unsigned long len)
{
    const char *p = (const char *)addr;
    const char *end = p + len;
    for (; p < end; p += 128)
        __asm__ volatile ("dcbi 0, %0" :: "r"(p) : "memory");
    __asm__ volatile ("sync" ::: "memory");
}

static void rep(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    fflush(stdout);
    if (g_report != NULL)
    {
        va_start(ap, fmt);
        vfprintf(g_report, fmt, ap);
        va_end(ap);
        fflush(g_report);
    }
}

#define printf(...) rep(__VA_ARGS__)

#define IN_BYTES (2u * 1024u * 1024u)   /* flat bitstream buffer */
#define OUT_BYTES (8u * 1024u * 1024u)  /* 4 M s16 samples = ~43 s stereo */

static uint8_t *in_buf;
static int16_t *out_buf;
static BenchParams params __attribute__((aligned(128)));
static BenchCtl ctl __attribute__((aligned(128)));

static long file_size(FILE *f)
{
    long n;
    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    return n;
}

/* Reference decode on the PPU: dr_mp3, exactly like the game does today. */
static int reference_decode(const uint8_t *mp3, uint32_t bytes,
                            int16_t *pcm, uint32_t pcm_capacity,
                            uint32_t *frames, uint32_t *samples,
                            uint32_t *spf_out)
{
    drmp3dec dec;
    drmp3dec_frame_info info;
    uint32_t pos = 0, out = 0;
    int16_t frame[1152 * 2];

    drmp3dec_init(&dec);
    *frames = 0;
    *samples = 0;

    while (pos < bytes)
    {
        int n = drmp3dec_decode_frame(&dec, mp3 + pos, (int)(bytes - pos),
                                      frame, &info);
        uint32_t spf, ch, i;
        int used = info.frame_bytes;
        if (n <= 0 || used <= 0 || (uint32_t)used > bytes - pos)
            break;
        ch = (uint32_t)info.channels;
        spf = (uint32_t)n;
        if (*spf_out == 0)
            *spf_out = spf;
        for (i = 0; i < spf * ch; i++)
        {
            if (out >= pcm_capacity)
                return -1;
            pcm[out++] = frame[i];
        }
        pos += (uint32_t)used;
        (*frames)++;
    }
    *samples = out;
    return 0;
}

int main(int argc, char *argv[])
{
    sysSpuImage image;
    sys_spu_group_t group;
    sys_spu_thread_t thread;
    sys_event_queue_t evq;
    sys_event_t event;
    sysSpuThreadArgument arg = { 0, 0, 0, 0 };
    sysSpuThreadGroupAttribute grpattr;
    sysSpuThreadAttribute attr;
    sys_event_queue_attr_t evqattr = { SYS_EVENT_QUEUE_FIFO,
                                       SYS_EVENT_QUEUE_PPU, "benchEvQ" };
    FILE *f;
    long size;
    uint32_t frames_spu, frames_ref, samples_ref, spf_ref = 0;
    int rc;
    uint32_t i;

    MARK("1 main entry");
    setvbuf(stdout, NULL, _IONBF, 0);
    g_report = fopen("/dev_hdd0/tmp/spu_bench.txt", "w");
    printf("bench: start (%s)\n", BENCH_TAG);
    MARK("2 report open");

    /* RPCS3 launches a .self without argv, so the MP3 is embedded by the
     * build. An explicit path still works when the PPU binary is run from a
     * shell with arguments. */
    if (argc >= 2)
    {
        f = fopen(argv[1], "rb");
        if (!f)
        {
            printf("cannot open %s\n", argv[1]);
            return 1;
        }
        size = file_size(f);
        if (size <= 0 || (unsigned long)size > IN_BYTES)
        {
            printf("bad file size %ld\n", size);
            fclose(f);
            return 1;
        }
    }
    else
    {
        f = NULL;
        size = (long)music_mp3_size;
        printf("bench: embedded music.mp3, %ld bytes\n", size);
    }

    in_buf = (uint8_t *)memalign(128, IN_BYTES);
    out_buf = (int16_t *)memalign(128, OUT_BYTES);
    if (!in_buf || !out_buf)
    {
        printf("alloc failed\n");
        return 1;
    }
    memset(in_buf, 0, IN_BYTES);
    memset(out_buf, 0, OUT_BYTES);
    printf("bench: buffers ok (in %u, out %u bytes)\n", IN_BYTES, OUT_BYTES);
    MARK("3 buffers alloc");
    if (f != NULL)
    {
        if (fread(in_buf, 1, (size_t)size, f) != (size_t)size)
        {
            printf("short read\n");
            fclose(f);
            return 1;
        }
        fclose(f);
        printf("bench: %s, %ld bytes\n", argv[1], size);
    }
    else
    {
        memcpy(in_buf, music_mp3, (size_t)size);
    }

    /* ---- run the SPU decoder ---- */
    sysSpuThreadGroupAttributeInitialize(grpattr);
    sysSpuThreadAttributeInitialize(attr);

    sysSpuInitialize(6, 0);
    printf("bench: sysSpuInitialize done\n");
    MARK("4 sysSpuInitialize");
    rc = sysSpuImageImport(&image, spu_bin, 0);
    if (rc != 0)
    {
        printf("image import failed: %d\n", rc);
        return 1;
    }
    printf("bench: image import ok\n");
    MARK("5 sysSpuImageImport");
    sysSpuThreadGroupAttributeName(grpattr, "benchgrp");
    sysSpuThreadAttributeName(attr, "benchthr");
    sysSpuThreadGroupCreate(&group, 1, 100, &grpattr);
    sysEventQueueCreate(&evq, &evqattr, 0x4242, 16);

    params.in_ea = (uint64_t)(uintptr_t)in_buf;
    params.in_bytes = (uint32_t)size;
    params.in_size = (uint32_t)size;
    params.out_ea = (uint64_t)(uintptr_t)out_buf;
    params.out_size = OUT_BYTES;
    params.ctl_ea = (uint64_t)(uintptr_t)&ctl;
    memset(&ctl, 0, sizeof(ctl));
    params.alive = 0;

    arg.arg0 = (uint64_t)(uintptr_t)&params;
    sysSpuThreadInitialize(&thread, group, 0, &image, &attr, &arg);
    sysSpuThreadSetConfiguration(thread,
                                 SPU_SIGNAL1_OVERWRITE | SPU_SIGNAL2_OVERWRITE);
    sysSpuThreadConnectEvent(thread, evq, SPU_THREAD_EVENT_USER, SPUP);
    sysSpuThreadGroupStart(group);

    printf("bench: spu running, polling the control block\n");
    MARK("6 group started");

    /* sysEventQueueReceive blocks and RPCS3 ignores its timeout, so the job
     * is tracked through the control block instead: the SPU publishes a stage
     * and the PPU polls it. Completion is stage 3, written before the SPU
     * sends its event, so the event is not needed for correctness. */
    {
        u64 t0 = (u64)sysGetSystemTime();
        u64 last_print = 0;
        u64 stall_from = 0;
        uint64_t last_frames = ~0ULL;
        int finished = 0;
        unsigned long iter = 0;

        /* First instructions of the loop, before any cache op or clock read:
         * if this line never reaches the file the loop itself is not running. */
        MARK("7 loop enter");
        file_line("LOOP enter\n");

        for (;; iter++)
        {
            u64 now;
            u64 elapsed;
            char line[128];

            if ((iter & 63UL) == 0)
                file_line("LOOP iter\n");

            cache_invalidate(&params, sizeof(params));
            cache_invalidate(&ctl, sizeof(ctl));
            now = (u64)sysGetSystemTime();
            elapsed = now - t0;

            if (ctl.stage == 3 && ctl.magic == BENCH_CTL_MAGIC)
            {
                finished = 1;
                printf("bench: spu finished (stage 3, frames %llu)\n",
                       (unsigned long long)ctl.frames_done);
                MARK("7 control block done");
                break;
            }
            /* Show the first pass immediately, then every 500 ms. */
            if (iter == 0 || elapsed - last_print > 500ULL * 1000ULL)
            {
                last_print = elapsed;
                snprintf(line, sizeof(line),
                         "poll %lu: %llu ms alive=%08x stage=%u frames=%llu\n",
                         iter, (unsigned long long)(elapsed / 1000ULL),
                         params.alive, ctl.stage,
                         (unsigned long long)ctl.frames_done);
                printf("poll: %s", line + 6);
                file_line(line);
            }
            if (ctl.frames_done != last_frames)
            {
                last_frames = ctl.frames_done;
                stall_from = elapsed;
            }
            else if (iter > 200 && elapsed - stall_from > 5ULL * 1000ULL * 1000ULL &&
                     ctl.stage != 3)
            {
                printf("bench: no progress for 5 s at stage %u\n", ctl.stage);
                MARK("7c stalled");
                break;
            }
            /* Iteration cap as a clock-independent backstop: each pass is
             * roughly 5 ms, so this is about 60 s of spinning. */
            if (iter > 12000)
            {
                printf("bench: iteration cap reached\n");
                MARK("7e iter cap");
                break;
            }
            /* Short idle gap. Counted, not timed: if sysGetSystemTime() does
             * not advance under the emulator, a clock-bounded spin would hang
             * here and hide everything after the first poll. */
            {
                volatile unsigned long spin = 0;
                while (spin < 40000UL)
                    spin++;
            }
        }
        file_line(finished ? "LOOP finished\n" : "LOOP exit not finished\n");

        if (!finished)
        {
            cache_invalidate(&params, sizeof(params));
            cache_invalidate(&ctl, sizeof(ctl));
            printf("diag: spu alive word   %08x (%s)\n", params.alive,
                   params.alive == BENCH_ALIVE ? "SPU ENTERED MAIN"
                                               : "SPU NEVER RAN");
            printf("diag: ctl magic        %08x\n", ctl.magic);
            printf("diag: ctl stage        %u (0 none,1 params,2 loop,3 done)\n",
                   ctl.stage);
            printf("diag: frames done      %llu\n",
                   (unsigned long long)ctl.frames_done);
            printf("diag: bytes consumed   %llu\n",
                   (unsigned long long)ctl.bytes_consumed);
            MARK("7b not finished");
            sysSpuThreadGroupTerminate(group, 0);
        }
    }

    sysSpuThreadGroupJoin(group, NULL, NULL);
    sysSpuThreadDisconnectEvent(thread, SPU_THREAD_EVENT_USER, SPUP);
    sysSpuThreadGroupDestroy(group);
    sysSpuImageClose(&image);
    printf("bench: spu joined (magic %08x, frames %llu)\n",
           ctl.magic, (unsigned long long)ctl.frames_done);
    MARK("7d group joined");

    if (ctl.magic != BENCH_CTL_MAGIC)
    {
        printf("SPU produced no control block (magic %08x)\n", ctl.magic);
        return 1;
    }
    frames_spu = (uint32_t)ctl.frames_done;

    /* ---- reference decode on the PPU ---- */
    {
        int16_t *ref = (int16_t *)memalign(128, OUT_BYTES);
        if (!ref)
        {
            printf("alloc failed\n");
            return 1;
        }
        memset(ref, 0, OUT_BYTES);
        if (reference_decode(in_buf, (uint32_t)size, ref,
                             OUT_BYTES / 2, &frames_ref, &samples_ref,
                             &spf_ref) != 0)
        {
            printf("reference decode overflow\n");
            return 1;
        }

        {
            uint32_t n = (uint32_t)ctl.pcm_samples;
            if (samples_ref < n)
                n = samples_ref;
            {
                long long max_abs = 0;
                double se = 0.0, sig = 0.0;
                uint32_t diff = 0;
                for (i = 0; i < n; i++)
                {
                    long long d = (long long)out_buf[i] - (long long)ref[i];
                    long long a = d < 0 ? -d : d;
                    if (a != 0)
                        diff++;
                    if (a > max_abs)
                        max_abs = a;
                    se += (double)d * (double)d;
                    sig += (double)ref[i] * (double)ref[i];
                }
                printf("\n");
                printf("frames            SPU %u   PPU %u\n",
                       frames_spu, frames_ref);
                printf("samples           SPU %llu (decoded %llu)  PPU %u\n",
                       (unsigned long long)ctl.pcm_samples,
                       (unsigned long long)ctl.samples_decoded, samples_ref);
                printf("samples/frame     %llu (ref %u)\n",
                       (unsigned long long)ctl.samples_per_frame, spf_ref);
                printf("cycles total      %llu\n",
                       (unsigned long long)ctl.cycles_total);
                printf("cycles decode     %llu\n",
                       (unsigned long long)ctl.cycles_decode);
                printf("cycles max frame  %llu\n",
                       (unsigned long long)ctl.cycles_max_frame);
                printf("bytes consumed    %llu of %ld\n",
                       (unsigned long long)ctl.bytes_consumed, size);
                printf("frames bad        %llu  status %u\n",
                       (unsigned long long)ctl.frames_bad, ctl.status);
                if (n > 0)
                {
                    double snr = (se > 0.0 && sig > 0.0)
                                     ? 10.0 * log10(sig / se)
                                     : 999.0;
                    printf("compared samples  %u\n", n);
                    printf("differing samples %u (%.6f%%)\n", diff,
                           n ? (100.0 * diff / n) : 0.0);
                    printf("max abs error     %lld\n", max_abs);
                    printf("snr               %.2f dB%s\n", snr,
                           max_abs == 0 ? "  (bit-exact)" : "");
                    if (frames_spu > 0)
                    {
                        double cyc = (double)ctl.cycles_decode / frames_spu;
                        double rt = (double)ctl.cycles_max_frame /
                                    (24.0e-3 * 3.2e9);
                        printf("cycles/frame avg  %.1f\n", cyc);
                        printf("worst frame       %.3f x realtime "
                               "(24 ms @ 3.2 GHz)\n", rt);
                    }
                }
                else
                {
                    printf("no PCM produced\n");
                }
            }
        }
        free(ref);
    }

    MARK("8 done");
    printf("bench: done\n");
    if (g_report != NULL)
        fclose(g_report);
    free(in_buf);
    free(out_buf);
    return 0;
}
