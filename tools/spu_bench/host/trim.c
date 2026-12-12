/* Trim an MP3 to its first N frames.
 *
 * The bench embeds its input in the PPU ELF, and a multi-megabyte data
 * segment is several times larger than a normal homebrew app: RPCS3 failed
 * to lock the process image. Embedding a short excerpt keeps the binary
 * small while still exercising the real bitstream (bit-exactness on real
 * frames is what the gate needs; the full track is available through the
 * file override).
 *
 * Build: gcc -O2 -I../common trim.c ../common/dr_mp3.c -o trim
 * Usage: trim <in.mp3> <out.mp3> <frames>
 */

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

#include "dr_mp3.h"

int main(int argc, char **argv)
{
    FILE *f;
    long size;
    uint8_t *in;
    uint32_t pos = 0, frames = 0, want;
    drmp3dec dec;
    drmp3dec_frame_info info;

    if (argc < 4)
    {
        fprintf(stderr, "usage: %s <in.mp3> <out.mp3> <frames>\n", argv[0]);
        return 1;
    }
    want = (uint32_t)strtoul(argv[3], NULL, 10);
    if (want == 0)
        want = 600;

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
    while (pos < (uint32_t)size && frames < want)
    {
        /* Decode only to learn the frame length; PCM is discarded. */
        int n = drmp3dec_decode_frame(&dec, in + pos, (int)((uint32_t)size - pos),
                                      NULL, &info);
        if (n <= 0 || info.frame_bytes <= 0 ||
            (uint32_t)info.frame_bytes > (uint32_t)size - pos)
            break;
        pos += (uint32_t)info.frame_bytes;
        frames++;
    }

    f = fopen(argv[2], "wb");
    if (!f)
    {
        fprintf(stderr, "cannot write %s\n", argv[2]);
        return 1;
    }
    if (fwrite(in, 1, pos, f) != pos)
    {
        fprintf(stderr, "write failed\n");
        return 1;
    }
    fclose(f);
    printf("trim: %u frames, %u bytes -> %s\n", frames, pos, argv[2]);
    free(in);
    return 0;
}
