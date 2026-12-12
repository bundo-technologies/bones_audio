/* Shared layout between the PPU driver and the SPU decoder.
 *
 * The two sides run on different ISAs, so nothing here may assume a common
 * ABI beyond "plain 64-bit fields, naturally aligned". Every member is a
 * fixed-width integer and the structs are padded by hand to a 128-byte
 * multiple so a single mfc_get/mfc_put moves the whole record.
 */

#ifndef BONES_SPU_BENCH_H
#define BONES_SPU_BENCH_H

#ifdef __cplusplus
extern "C" {
#endif

/* "BENC": the control block was written by the SPU decoder. */
#define BENCH_CTL_MAGIC 0x42454E43u

/* "ALIV": proves the SPU thread reached its entry point, written before any
 * bitstream DMA so a hang in the first transfer is distinguishable from the
 * thread never starting. */
#define BENCH_ALIVE 0x414C4956u

/* SPU -> PPU user-event port that reports job completion. */
#define BENCH_SPUP_EVENT_EXIT 8u

/* Job description, PPU -> SPU (arg0 = EA of this record). */
typedef struct
{
    uint64_t in_ea;        /* main-memory MP3 bitstream */
    uint32_t in_bytes;     /* total bytes available */
    uint32_t in_size;      /* ring size; == in_bytes for a flat buffer */
    uint64_t out_ea;       /* main-memory PCM ring (s16, interleaved) */
    uint32_t out_size;     /* ring size in bytes */
    uint32_t alive;        /* SPU writes BENCH_ALIVE as its first action */
    uint64_t ctl_ea;       /* main-memory control block */
    uint64_t reserved1[8]; /* pad to 128 bytes */
} BenchParams;

/* Result block, SPU -> PPU. */
typedef struct
{
    uint32_t magic;            /* BENCH_CTL_MAGIC once the SPU ran */
    uint32_t status;           /* 0 running, 1 ok, 2 decoder error */
    uint64_t frames_done;
    uint64_t frames_bad;
    uint64_t samples_per_frame;/* 1152 for MPEG-1 Layer III */
    uint64_t cycles_total;     /* decrementer ticks, DMA + decode */
    uint64_t cycles_decode;    /* decrementer ticks inside decode calls */
    uint64_t cycles_max_frame; /* worst single decode */
    uint64_t bytes_consumed;
    uint64_t pcm_samples;      /* s16 samples written to the ring */
    uint64_t samples_decoded;  /* s16 samples decoded in total */
    uint32_t stage;            /* coarse progress: 1 params, 2 loop, 3 done */
    uint32_t reserved0;
    uint64_t reserved[4];      /* pad to 128 bytes */
} BenchCtl;

#ifdef __cplusplus
}
#endif

#endif /* BONES_SPU_BENCH_H */
