/* Host simulation of the SPU decode loop in tools/spu_bench/spu/source/main.c.
 * Replaces mfc_get/mfc_put with memcpy against a flat "main memory" buffer so
 * the fetch/compact/decode loop can be validated without a PS3. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "dr_mp3.h"

#define IN_BYTES 32768u
#define FRAME_MAX 2304u

typedef struct { uint64_t in_ea; uint32_t in_bytes, in_size; uint64_t out_ea; uint32_t out_size, alive; uint64_t ctl_ea; uint64_t r[8]; } P;
typedef struct { uint32_t magic, status; uint64_t frames_done, frames_bad, spf, ct, cd, cm, bc, pcm, dec; uint32_t stage, r0; uint64_t r[4]; } C;

static uint8_t mem_in[8u<<20];
static int16_t mem_out[8u<<20];

static uint8_t s_in[IN_BYTES];
static int16_t s_out[8192];
static drmp3dec s_dec;
static drmp3dec_frame_info s_info;
static C ctl;

static uint32_t fetch_in(P *p, uint32_t from, uint32_t at, uint32_t want) {
    uint32_t pos = from % p->in_size;
    uint32_t chunk = p->in_size - pos;
    if (chunk > want) chunk = want;
    if (chunk > IN_BYTES - at) chunk = IN_BYTES - at;
    if (!chunk) return 0;
    memcpy(s_in + at, mem_in + pos, chunk);   /* mfc_get */
    return chunk;
}
static void push_out(P *p, uint32_t *head, const int16_t *pcm, uint32_t samples) {
    uint32_t bytes = samples * 2u, pos = *head % p->out_size;
    const uint8_t *src = (const uint8_t *)pcm;
    ctl.dec += samples;
    while (bytes > 0) {
        uint32_t chunk = bytes;
        if (chunk > p->out_size - pos) chunk = p->out_size - pos;
        if (chunk > 16384u) chunk = 16384u;
        if (*head + chunk > p->out_size) return;
        memcpy((uint8_t*)mem_out + pos, src, chunk);  /* mfc_put */
        bytes -= chunk; src += chunk; pos = (pos + chunk) % p->out_size;
        *head += chunk; ctl.pcm += chunk / 2u;
    }
}
int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb");
    P p; memset(&p, 0, sizeof p);
    p.in_size = p.in_bytes = (uint32_t)fread(mem_in, 1, sizeof mem_in, f); fclose(f);
    p.out_size = sizeof mem_out;
    uint32_t consumed = 0, rd = 0, wr = 0, out_head = 0;
    drmp3dec_init(&s_dec);
    for (;;) {
        if (wr - rd < FRAME_MAX && consumed + (wr - rd) < p.in_bytes) {
            uint32_t want = p.in_bytes - consumed - (wr - rd);
            if (want > IN_BYTES - wr) want = IN_BYTES - wr;
            wr += fetch_in(&p, consumed + (wr - rd), wr, want);
        }
        if (rd > IN_BYTES / 2) { uint32_t i, keep = wr - rd; for (i=0;i<keep;i++) s_in[i]=s_in[rd+i]; rd=0; wr=keep; }
        { uint32_t avail = wr - rd; int decoded; uint32_t fb, spf, ch;
          if (!avail) break;
          decoded = drmp3dec_decode_frame(&s_dec, s_in + rd, (int)avail, s_out, &s_info);
          fb = (uint32_t)s_info.frame_bytes;
          if (decoded <= 0 || !fb || fb > avail) { ctl.frames_bad++; break; }
          ch = (uint32_t)s_info.channels; spf = (uint32_t)decoded;
          if (!ctl.spf) ctl.spf = spf;
          push_out(&p, &out_head, s_out, spf * ch);
          rd += fb; consumed += fb;
          ctl.frames_done++; ctl.bc = consumed; }
    }
    { uint64_t h = 1469598103934665603ULL; uint32_t i;
      for (i = 0; i < ctl.pcm && i < (sizeof mem_out / 2); i++) {
          h ^= (uint64_t)(uint16_t)mem_out[i]; h *= 1099511628211ULL; }
      printf("pcm fnv1a64     0x%016llx\n", (unsigned long long)h); }
    printf("frames=%llu bad=%llu spf=%llu samples=%llu written=%llu\n",
        (unsigned long long)ctl.frames_done, (unsigned long long)ctl.frames_bad,
        (unsigned long long)ctl.spf, (unsigned long long)ctl.dec,
        (unsigned long long)ctl.pcm);
    return 0;
}
