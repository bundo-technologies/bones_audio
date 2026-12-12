/* Host reference check for the SPU bench.
 *
 * Decodes the same MP3 with the same dr_mp3 extraction the SPU uses, on the
 * host (x86-64, little-endian, hardware FPU). This validates that the
 * extracted core is intact and prints the frame/sample counts and a stable
 * checksum the device run can be compared against.
 *
 * Build: gcc -O2 -I../common refcheck.c ../common/dr_mp3.c -lm
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "dr_mp3.h"

int main(int argc, char **argv)
{
    FILE *f;
    long size;
    uint8_t *in;
    int16_t frame[1152 * 2];
    drmp3dec dec;
    drmp3dec_frame_info info;
    uint32_t pos = 0, frames = 0, samples = 0, spf_seen = 0;
    uint64_t hash = 1469598103934665603ULL;   /* FNV-1a 64 */
    int max_abs = 0;

    if (argc < 2)
    {
        fprintf(stderr, "usage: %s <file.mp3>\n", argv[0]);
        return 1;
    }
    f = fopen(argv[1], "rb");
    if (!f)
    {
        fprintf(stderr, "cannot open %s\n", argv[1]);
        return 1;
    }
    fseek(f, 0, SEEK_END);
    size = ftell(f);
    fseek(f, 0, SEEK_SET);
    in = malloc((size_t)size);
    if (!in || fread(in, 1, (size_t)size, f) != (size_t)size)
    {
        fprintf(stderr, "read failed\n");
        return 1;
    }
    fclose(f);

    drmp3dec_init(&dec);
    while (pos < (uint32_t)size)
    {
        int n = drmp3dec_decode_frame(&dec, in + pos, (int)((uint32_t)size - pos),
                                      frame, &info);
        uint32_t spf, ch, i;
        int used = info.frame_bytes;
        if (n <= 0 || used <= 0 || (uint32_t)used > (uint32_t)size - pos)
            break;
        ch = (uint32_t)info.channels;
        spf = (uint32_t)n;
        if (!spf_seen)
            spf_seen = spf;
        for (i = 0; i < spf * ch; i++)
        {
            int v = frame[i];
            int a = v < 0 ? -v : v;
            if (a > max_abs) max_abs = a;
            hash ^= (uint64_t)(uint16_t)frame[i];
            hash *= 1099511628211ULL;
        }
        samples += spf * ch;
        pos += (uint32_t)used;
        frames++;
    }

    printf("file            %s\n", argv[1]);
    printf("bytes           %ld\n", size);
    printf("frames          %u\n", frames);
    printf("samples         %u\n", samples);
    printf("samples/frame   %u\n", spf_seen);
    printf("peak abs        %d\n", max_abs);
    printf("pcm fnv1a64     0x%016llx\n", (unsigned long long)hash);
    free(in);
    return 0;
}
