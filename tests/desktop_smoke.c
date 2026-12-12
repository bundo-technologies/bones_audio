/*
 * bones_audio desktop smoke test.
 *
 * Opens miniaudio's default device, registers one cue pointing at a synthetic
 * 200 ms tone written to a temp directory, plays it, pumps ba_update for a
 * moment and shuts down. Everything is the public ba_* ABI, so the test also
 * proves the C backend links on the host.
 *
 * Exit codes: 0 = pass, 77 = skipped (no audio device), 1 = failure.
 */

#include "../bindings/audio.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define RATE 48000
#define CHANNELS 2
#define SECONDS_NUM 1
#define SECONDS_DEN 5          /* 200 ms */

static void put_u16(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)(v & 0xffu);
    p[1] = (uint8_t)((v >> 8) & 0xffu);
}

static void put_u32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v & 0xffu);
    p[1] = (uint8_t)((v >> 8) & 0xffu);
    p[2] = (uint8_t)((v >> 16) & 0xffu);
    p[3] = (uint8_t)((v >> 24) & 0xffu);
}

/* Writes a stereo PCM16 sine at 440 Hz, little-endian like the real assets. */
static int write_tone(const char *path)
{
    const uint32_t frames = RATE * SECONDS_NUM / SECONDS_DEN;
    const uint32_t data_size = frames * CHANNELS * 2u;
    uint8_t header[44];
    FILE *file = fopen(path, "wb");
    uint32_t i;

    if (file == NULL)
        return 0;

    memcpy(header + 0, "RIFF", 4);
    put_u32(header + 4, 36u + data_size);
    memcpy(header + 8, "WAVE", 4);
    memcpy(header + 12, "fmt ", 4);
    put_u32(header + 16, 16);
    put_u16(header + 20, 1);                    /* PCM */
    put_u16(header + 22, CHANNELS);
    put_u32(header + 24, RATE);
    put_u32(header + 28, RATE * CHANNELS * 2u); /* byte rate */
    put_u16(header + 32, CHANNELS * 2u);        /* block align */
    put_u16(header + 34, 16);                   /* bits per sample */
    memcpy(header + 36, "data", 4);
    put_u32(header + 40, data_size);

    if (fwrite(header, 1, sizeof(header), file) != sizeof(header)) {
        fclose(file);
        return 0;
    }
    for (i = 0; i < frames; ++i) {
        /* Low volume so a speaker test is audible but not harsh. */
        double sample = 0.05 * 32767.0 *
            sin(2.0 * 3.14159265358979 * 440.0 * (double)i / RATE);
        uint8_t bytes[2];
        put_u16(bytes, (uint16_t)(int16_t)sample);
        if (fwrite(bytes, 1, 2, file) != 2 ||
            fwrite(bytes, 1, 2, file) != 2) {
            fclose(file);
            return 0;
        }
    }
    return fclose(file) == 0;
}

int main(void)
{
    char dir[] = "/tmp/ba_desktop_XXXXXX";
    char tone[512];
    const char *files[1];
    int i;

#ifdef BA_SMOKE_FORCE_SKIP
    /* CI self-check for the skip branch: prove the harness maps "no device"
     * to a clean SKIP without needing a machine without a sound card. */
    (void)dir; (void)tone; (void)files; (void)i;
    if (ba_init(dir))
        ba_shutdown();
    printf("desktop smoke: forced skip\n");
    return 77;
#endif

    if (mkdtemp(dir) == NULL) {
        fprintf(stderr, "desktop smoke: mkdtemp failed\n");
        return 1;
    }
    snprintf(tone, sizeof(tone), "%s/tone.wav", dir);
    if (!write_tone(tone)) {
        fprintf(stderr, "desktop smoke: could not write %s\n", tone);
        remove(tone);
        rmdir(dir);
        return 1;
    }

    if (!ba_init(dir)) {
        /* No ALSA/Pulse device (headless CI, no sound card): clean skip. */
        remove(tone);
        rmdir(dir);
        return 77;
    }
    if (!ba_ready()) {
        fprintf(stderr, "desktop smoke: ready flag not set\n");
        ba_shutdown();
        remove(tone);
        rmdir(dir);
        return 1;
    }

    ba_set_master_volume(0.5f);
    ba_set_sfx_volume(0.5f);
    ba_set_music_volume(0.0f);
    files[0] = "tone.wav";
    if (!ba_cue(0, 1.0f, files, 1)) {
        fprintf(stderr, "desktop smoke: cue registration failed\n");
        ba_shutdown();
        remove(tone);
        rmdir(dir);
        return 1;
    }

    ba_play(0);
    for (i = 0; i < 30; ++i) {      /* ~300 ms of pumping */
        ba_update();
        usleep(10000);
    }

    ba_music("");                   /* stop is a no-op without a track */
    ba_shutdown();
    remove(tone);
    rmdir(dir);
    printf("desktop smoke: device opened, cue played, shutdown clean\n");
    return 0;
}
