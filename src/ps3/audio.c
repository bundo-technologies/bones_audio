/*
 * bones_audio PS3 backend: small, allocation-free-at-runtime mixer.
 *
 * Fork of the game's platform/ps3/audio_bridge.c with the built-in cue table
 * removed. The caller owns the cue table: ba_cue(index, gain, files, count)
 * registers each clip (with N round-robin variants and a per-cue gain) after
 * ba_init, so the game's Sfx enum and manifest stay the only sources of truth.
 *
 * The cellAudio backend from miniaudio-ps3 owns the hardware device and its
 * worker thread. This file only provides the application callback: a fixed
 * voice pool over predecoded PCM clips. The game thread queues cue indices
 * into a single-producer/single-consumer ring, so the callback never calls
 * back into Nim, allocates, or takes a lock.
 */

#include "audio.h"

#include "../../bindings/audio.h"

#include "ma_ps3_cellaudio.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>

#define BA_QUEUE_MASK (BA_QUEUE_SIZE - 1)
#define BA_MUSIC_RING_MASK (BA_MUSIC_RING_FRAMES - 1u)

typedef struct {
    float *samples;          /* interleaved f32, BA_AUDIO_CHANNELS */
    uint32_t frames;
} AudioClip;

typedef struct {
    AudioClip clips[BA_MAX_VARIANTS];
    int count;               /* loaded variants, 0 when the cue is silent */
    int next;                /* round-robin cursor */
    float gain;              /* per-cue gain from ba_cue */
} AudioCue;

typedef struct {
    const AudioClip *clip;
    uint32_t position;
    uint32_t serial;
    float gain;
    int active;
} AudioVoice;

/* Allocated in ba_init for the fixed limits; no allocation per cue later. */
static AudioCue *g_cues;
static uint32_t *g_play_counts;
static AudioVoice g_voices[BA_MAX_VOICES];
static uint32_t g_voice_serial;

static volatile uint32_t g_queue_head;
static volatile uint32_t g_queue_tail;
static int g_queue[BA_QUEUE_SIZE];

static ma_context g_context;
static ma_device g_device;
static volatile int g_audio_ready;
static volatile float g_master_volume = 1.0f;
static int g_first_cue_logged;

static ma_decoder g_music_decoder;
static int g_music_decoder_ready;
static volatile int g_music_active;
static volatile uint32_t g_music_read;
static volatile uint32_t g_music_write;
static float g_music_ring[BA_MUSIC_RING_FRAMES * BA_AUDIO_CHANNELS];
static float g_music_temp[BA_MUSIC_CHUNK_FRAMES * BA_AUDIO_CHANNELS];
static char g_music_name[BA_MUSIC_NAME_MAX];
static char g_audio_root[BA_AUDIO_ROOT_MAX];
static volatile uint32_t g_music_underruns;
static volatile uint32_t g_music_frames_written;
static volatile uint32_t g_music_frames_consumed;
static volatile float g_sfx_volume = 0.90f;
static volatile float g_music_volume = 0.55f;

static void audio_log(const char *format, ...)
{
    va_list args;
    va_start(args, format);
    fputs("[ba-audio] ", stderr);
    vfprintf(stderr, format, args);
    fputc('\n', stderr);
    va_end(args);
    fflush(stderr);
}

static uint16_t read_u16(const uint8_t *p)
{
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t read_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int16_t read_s16(const uint8_t *p)
{
    return (int16_t)read_u16(p);
}

static void free_clip(AudioClip *clip)
{
    free(clip->samples);
    clip->samples = NULL;
    clip->frames = 0;
}

static void free_all_cues(void)
{
    int cue;
    if (g_cues == NULL)
        return;
    for (cue = 0; cue < BA_MAX_CUES; ++cue) {
        int variant;
        for (variant = 0; variant < g_cues[cue].count; ++variant)
            free_clip(&g_cues[cue].clips[variant]);
        g_cues[cue].count = 0;
        g_cues[cue].next = 0;
    }
}

/*
 * Minimal RIFF/WAVE reader.  The extractor writes 48 kHz stereo PCM16, but
 * mono and non-48 kHz files are handled with linear resampling so a locally
 * repacked asset set still works.  Every field is read little-endian
 * explicitly; the PS3 PPU is big-endian.
 */
static int load_wav(const char *path, AudioClip *out)
{
    FILE *file;
    long file_size;
    uint8_t *bytes = NULL;
    const uint8_t *fmt = NULL;
    uint32_t fmt_size = 0;
    const uint8_t *data = NULL;
    uint32_t data_size = 0;
    uint16_t format_tag, channels, bits, block_align;
    uint32_t sample_rate;
    uint32_t source_frames, output_frames;
    float *samples = NULL;
    uint32_t i;

    out->samples = NULL;
    out->frames = 0;

    file = fopen(path, "rb");
    if (file == NULL)
        return 0;
    if (fseek(file, 0, SEEK_END) != 0) {
        fclose(file);
        return 0;
    }
    file_size = ftell(file);
    if (file_size < 44 || fseek(file, 0, SEEK_SET) != 0) {
        fclose(file);
        return 0;
    }
    bytes = (uint8_t *)malloc((size_t)file_size);
    if (bytes == NULL) {
        fclose(file);
        return 0;
    }
    if (fread(bytes, 1, (size_t)file_size, file) != (size_t)file_size) {
        free(bytes);
        fclose(file);
        return 0;
    }
    fclose(file);

    if (memcmp(bytes, "RIFF", 4) != 0 || memcmp(bytes + 8, "WAVE", 4) != 0)
        goto fail;

    {
        uint32_t offset = 12;
        while (offset + 8 <= (uint32_t)file_size) {
            uint32_t chunk_size = read_u32(bytes + offset + 4);
            uint32_t payload = offset + 8;
            if (chunk_size > (uint32_t)file_size - payload)
                break;
            if (memcmp(bytes + offset, "fmt ", 4) == 0) {
                fmt = bytes + payload;
                fmt_size = chunk_size;
            } else if (memcmp(bytes + offset, "data", 4) == 0) {
                data = bytes + payload;
                data_size = chunk_size;
            }
            offset = payload + chunk_size + (chunk_size & 1u);
        }
    }

    if (fmt == NULL || fmt_size < 16 || data == NULL || data_size == 0)
        goto fail;

    format_tag = read_u16(fmt + 0);
    channels = read_u16(fmt + 2);
    sample_rate = read_u32(fmt + 4);
    block_align = read_u16(fmt + 12);
    bits = read_u16(fmt + 14);
    if (format_tag != 1 || (channels != 1 && channels != 2) ||
        bits != 16 || sample_rate == 0 || block_align == 0)
        goto fail;

    source_frames = data_size / ((uint32_t)channels * 2u);
    if (source_frames == 0)
        goto fail;

    if (sample_rate == BA_AUDIO_RATE) {
        output_frames = source_frames;
    } else {
        output_frames = (uint32_t)(((uint64_t)source_frames * BA_AUDIO_RATE +
                                    sample_rate - 1) / sample_rate);
    }
    if (output_frames == 0)
        goto fail;

    samples = (float *)malloc((size_t)output_frames * BA_AUDIO_CHANNELS *
                              sizeof(float));
    if (samples == NULL)
        goto fail;

    for (i = 0; i < output_frames; ++i) {
        uint32_t src_frame;
        float fraction = 0.0f;
        float left, right;

        if (sample_rate == BA_AUDIO_RATE) {
            src_frame = i;
        } else {
            uint64_t scaled = (uint64_t)i * sample_rate;
            src_frame = (uint32_t)(scaled / BA_AUDIO_RATE);
            fraction = (float)(scaled % BA_AUDIO_RATE) / (float)BA_AUDIO_RATE;
        }
        if (src_frame >= source_frames)
            src_frame = source_frames - 1;

        {
            const uint8_t *frame = data + (size_t)src_frame * channels * 2u;
            float l0 = (float)read_s16(frame) / 32768.0f;
            float r0 = channels > 1
                           ? (float)read_s16(frame + 2) / 32768.0f
                           : l0;
            left = l0;
            right = r0;
            if (fraction > 0.0f && src_frame + 1 < source_frames) {
                const uint8_t *next = frame + channels * 2u;
                float l1 = (float)read_s16(next) / 32768.0f;
                float r1 = channels > 1
                               ? (float)read_s16(next + 2) / 32768.0f
                               : l1;
                left += (l1 - left) * fraction;
                right += (r1 - right) * fraction;
            }
        }
        samples[i * 2 + 0] = left;
        samples[i * 2 + 1] = right;
    }

    free(bytes);
    out->samples = samples;
    out->frames = output_frames;
    return 1;

fail:
    free(samples);
    free(bytes);
    return 0;
}

int ba_cue(int index, float gain, const char *const *files, int count)
{
    char path[512];
    int variants;
    int variant;
    int loaded = 0;

    if (!g_audio_ready || g_cues == NULL)
        return 0;
    if (index < 0 || index >= BA_MAX_CUES) {
        audio_log("cue %d out of range (max %d)", index, BA_MAX_CUES);
        return 0;
    }
    if (files == NULL || count <= 0)
        return 0;

    variants = count;
    if (variants > BA_MAX_VARIANTS) {
        audio_log("cue %d: %d variants capped at %d", index, variants,
                  BA_MAX_VARIANTS);
        variants = BA_MAX_VARIANTS;
    }

    /* Re-registration is allowed: drop the previous clips first. */
    for (variant = 0; variant < g_cues[index].count; ++variant)
        free_clip(&g_cues[index].clips[variant]);

    for (variant = 0; variant < variants; ++variant) {
        if (files[variant] == NULL)
            continue;
        snprintf(path, sizeof(path), "%s/%s", g_audio_root, files[variant]);
        if (load_wav(path, &g_cues[index].clips[loaded]))
            ++loaded;
        else
            audio_log("cue %d: missing %s", index, path);
    }

    g_cues[index].gain = gain;
    g_cues[index].next = 0;
    __sync_synchronize();
    /* count is the published field the audio callback polls. */
    g_cues[index].count = loaded;
    return loaded > 0;
}

static void start_voice(int cue_index)
{
    AudioCue *cue;
    AudioClip *clip;
    AudioVoice *voice = NULL;
    int i;
    int slot = -1;
    int variant;

    if (g_cues == NULL || cue_index < 0 || cue_index >= BA_MAX_CUES)
        return;
    cue = &g_cues[cue_index];
    if (cue->count <= 0)
        return;

    variant = cue->next++ % cue->count;
    clip = &cue->clips[variant];

    for (i = 0; i < BA_MAX_VOICES; ++i) {
        if (!g_voices[i].active) {
            slot = i;
            break;
        }
    }
    if (slot < 0) {
        uint32_t oldest = UINT32_MAX;
        for (i = 0; i < BA_MAX_VOICES; ++i) {
            if (g_voices[i].serial < oldest) {
                oldest = g_voices[i].serial;
                slot = i;
            }
        }
    }
    voice = &g_voices[slot];
    voice->clip = clip;
    voice->position = 0;
    voice->serial = ++g_voice_serial;
    voice->gain = cue->gain;
    voice->active = 1;
}

static void drain_queue(void)
{
    uint32_t tail = g_queue_tail;
    while (tail != g_queue_head) {
        int cue = g_queue[tail];
        tail = (tail + 1u) & BA_QUEUE_MASK;
        start_voice(cue);
    }
    g_queue_tail = tail;
}

static uint32_t music_free_frames(void)
{
    uint32_t used = g_music_write - g_music_read;
    if (used >= BA_MUSIC_RING_FRAMES)
        return 0;
    return BA_MUSIC_RING_FRAMES - used;
}

static uint32_t music_write_frames(const float *samples, uint32_t frames)
{
    uint32_t write = g_music_write;
    uint32_t first;
    uint32_t second;
    uint32_t free_frames = music_free_frames();

    if (frames > free_frames)
        frames = free_frames;
    if (frames == 0)
        return 0;

    first = BA_MUSIC_RING_FRAMES - (write & BA_MUSIC_RING_MASK);
    if (first > frames)
        first = frames;
    second = frames - first;

    memcpy(&g_music_ring[(write & BA_MUSIC_RING_MASK) * BA_AUDIO_CHANNELS],
           samples, (size_t)first * BA_AUDIO_CHANNELS * sizeof(float));
    if (second > 0) {
        memcpy(&g_music_ring[0],
               samples + (size_t)first * BA_AUDIO_CHANNELS,
               (size_t)second * BA_AUDIO_CHANNELS * sizeof(float));
    }
    __sync_synchronize();
    g_music_write = write + frames;
    g_music_frames_written += frames;
    return frames;
}

static void music_stop_internal(void)
{
    g_music_active = 0;
    __sync_synchronize();
    if (g_music_decoder_ready) {
        ma_decoder_uninit(&g_music_decoder);
        g_music_decoder_ready = 0;
    }
    g_music_name[0] = '\0';
}

static void music_fill(uint32_t target_frames)
{
    int guard = 0;

    if (!g_music_decoder_ready)
        return;
    while (music_free_frames() > 0 &&
           (g_music_write - g_music_read) < target_frames &&
           guard++ < 256) {
        ma_uint64 frames_read = 0;
        ma_result result = ma_decoder_read_pcm_frames(
            &g_music_decoder, g_music_temp, BA_MUSIC_CHUNK_FRAMES,
            &frames_read);
        if (result != MA_SUCCESS && result != MA_AT_END)
            break;
        if (frames_read == 0) {
            if (ma_decoder_seek_to_pcm_frame(&g_music_decoder, 0) !=
                MA_SUCCESS)
                break;
            continue;
        }
        if (music_write_frames(g_music_temp, (uint32_t)frames_read) == 0)
            break;
    }
}

void ba_music(const char *name)
{
    char path[512];
    ma_decoder_config config;
    ma_result result;

    if (!g_audio_ready)
        return;
    if (name == NULL || name[0] == '\0' || strcmp(name, "none") == 0) {
        if (g_music_active || g_music_decoder_ready) {
            music_stop_internal();
            audio_log("music stopped");
        }
        return;
    }
    if (g_music_active && strcmp(name, g_music_name) == 0)
        return;

    music_stop_internal();
    snprintf(path, sizeof(path), "%s/music/%s.mp3", g_audio_root, name);
    config = ma_decoder_config_init(ma_format_f32, BA_AUDIO_CHANNELS,
                                    BA_AUDIO_RATE);
    result = ma_decoder_init_file(path, &config, &g_music_decoder);
    if (result != MA_SUCCESS) {
        audio_log("music %s unavailable (%d)", name, (int)result);
        return;
    }
    g_music_decoder_ready = 1;
    g_music_read = 0;
    g_music_write = 0;
    snprintf(g_music_name, sizeof(g_music_name), "%s", name);
    music_fill(BA_MUSIC_FILL_FRAMES);
    if ((g_music_write - g_music_read) == 0) {
        audio_log("music %s decoded no frames", name);
        music_stop_internal();
        return;
    }
    __sync_synchronize();
    g_music_active = 1;
    audio_log("music %s", name);
}

void ba_update(void)
{
    /* Non-blocking: only tops the ring up when it runs low. */
    if (!g_audio_ready || !g_music_active)
        return;
    if ((g_music_write - g_music_read) < BA_MUSIC_REFILL_FRAMES)
        music_fill(BA_MUSIC_FILL_FRAMES);
}

static void audio_callback(ma_device *device, void *output,
                           const void *input, ma_uint32 frame_count)
{
    float *destination = (float *)output;
    float master = g_master_volume;
    uint32_t frames = frame_count;
    uint32_t i;
    int v;

    (void)device;
    (void)input;

    if (destination == NULL)
        return;
    memset(destination, 0, (size_t)frames * BA_AUDIO_CHANNELS * sizeof(float));

    drain_queue();

    for (v = 0; v < BA_MAX_VOICES; ++v) {
        AudioVoice *voice = &g_voices[v];
        const AudioClip *clip;
        uint32_t remaining, count, frame;

        if (!voice->active)
            continue;
        clip = voice->clip;
        if (clip == NULL || clip->samples == NULL) {
            voice->active = 0;
            continue;
        }
        if (voice->position >= clip->frames) {
            voice->active = 0;
            continue;
        }

        remaining = clip->frames - voice->position;
        count = remaining < frames ? remaining : frames;
        {
            float gain = voice->gain * g_sfx_volume * master;
            const float *source = clip->samples + (size_t)voice->position * 2;
            for (frame = 0; frame < count; ++frame) {
                destination[frame * 2 + 0] += source[frame * 2 + 0] * gain;
                destination[frame * 2 + 1] += source[frame * 2 + 1] * gain;
            }
        }
        voice->position += count;
        if (voice->position >= clip->frames)
            voice->active = 0;
    }

    if (g_music_active) {
        uint32_t read = g_music_read;
        uint32_t available = g_music_write - read;
        uint32_t count = available < frames ? available : frames;
        float gain = g_music_volume * master;

        for (i = 0; i < count; ++i) {
            uint32_t index = (read + i) & BA_MUSIC_RING_MASK;
            destination[i * 2 + 0] +=
                g_music_ring[index * 2 + 0] * gain;
            destination[i * 2 + 1] +=
                g_music_ring[index * 2 + 1] * gain;
        }
        if (count < frames)
            ++g_music_underruns;
        __sync_synchronize();
        g_music_read = read + count;
        g_music_frames_consumed += count;
    }

    for (i = 0; i < frames * BA_AUDIO_CHANNELS; ++i) {
        if (destination[i] > 1.0f)
            destination[i] = 1.0f;
        else if (destination[i] < -1.0f)
            destination[i] = -1.0f;
    }
}

int ba_init(const char *root)
{
    ma_backend backends[] = { ma_backend_custom };
    ma_context_config context_config;
    ma_device_config device_config;
    ma_result result;

    if (g_audio_ready)
        return 1;
    if (root == NULL)
        root = "";

    /* Fixed limits, allocated once: no per-cue allocation after init. */
    g_cues = (AudioCue *)calloc(BA_MAX_CUES, sizeof(AudioCue));
    g_play_counts = (uint32_t *)calloc(BA_MAX_CUES, sizeof(uint32_t));
    if (g_cues == NULL || g_play_counts == NULL) {
        free(g_cues);
        free(g_play_counts);
        g_cues = NULL;
        g_play_counts = NULL;
        audio_log("out of memory for the cue table");
        return 0;
    }

    memset(g_voices, 0, sizeof(g_voices));
    g_voice_serial = 0;
    g_queue_head = 0;
    g_queue_tail = 0;
    g_master_volume = 1.0f;
    g_sfx_volume = 0.90f;
    g_music_volume = 0.55f;
    g_first_cue_logged = 0;
    g_music_active = 0;
    g_music_decoder_ready = 0;
    g_music_read = 0;
    g_music_write = 0;
    g_music_name[0] = '\0';
    g_music_underruns = 0;
    g_music_frames_written = 0;
    g_music_frames_consumed = 0;
    snprintf(g_audio_root, sizeof(g_audio_root), "%s", root);

    context_config = ma_context_config_init();
    ma_ps3_context_config_init(&context_config);
    result = ma_context_init(backends, 1, &context_config, &g_context);
    if (result != MA_SUCCESS) {
        audio_log("ma_context_init failed: %d", (int)result);
        free_all_cues();
        free(g_cues);
        free(g_play_counts);
        g_cues = NULL;
        g_play_counts = NULL;
        return 0;
    }

    device_config = ma_ps3_device_config_init(ma_device_type_playback);
    device_config.dataCallback = audio_callback;
    device_config.pUserData = NULL;
    result = ma_device_init(&g_context, &device_config, &g_device);
    if (result != MA_SUCCESS) {
        audio_log("ma_device_init failed: %d", (int)result);
        ma_context_uninit(&g_context);
        free(g_cues);
        free(g_play_counts);
        g_cues = NULL;
        g_play_counts = NULL;
        return 0;
    }

    result = ma_device_start(&g_device);
    if (result != MA_SUCCESS) {
        audio_log("ma_device_start failed: %d", (int)result);
        ma_device_uninit(&g_device);
        ma_context_uninit(&g_context);
        free(g_cues);
        free(g_play_counts);
        g_cues = NULL;
        g_play_counts = NULL;
        return 0;
    }

    g_audio_ready = 1;
    audio_log("cellAudio ready: %d Hz, %d ch, %d cues x %d variants",
              BA_AUDIO_RATE, BA_AUDIO_CHANNELS, BA_MAX_CUES, BA_MAX_VARIANTS);
    return 1;
}

void ba_shutdown(void)
{
    int cue;
    if (!g_audio_ready)
        return;
    g_audio_ready = 0;
    music_stop_internal();
    ma_device_stop(&g_device);
    ma_device_uninit(&g_device);
    ma_context_uninit(&g_context);
    if (g_cues != NULL && g_play_counts != NULL) {
        for (cue = 0; cue < BA_MAX_CUES; ++cue) {
            if (g_play_counts[cue] != 0)
                audio_log("cue %d played %u time(s)", cue, g_play_counts[cue]);
        }
    }
    if (g_music_frames_written != 0)
        audio_log("music frames written=%u consumed=%u underruns=%u",
                  g_music_frames_written, g_music_frames_consumed,
                  g_music_underruns);
    free_all_cues();
    free(g_cues);
    free(g_play_counts);
    g_cues = NULL;
    g_play_counts = NULL;
    audio_log("stopped");
}

void ba_play(int cue)
{
    uint32_t head;
    uint32_t next;

    if (!g_audio_ready || g_cues == NULL)
        return;
    if (cue < 0 || cue >= BA_MAX_CUES)
        return;
    if (g_cues[cue].count <= 0)
        return;

    if (!g_first_cue_logged) {
        g_first_cue_logged = 1;
        audio_log("first cue %d", cue);
    }
    ++g_play_counts[cue];

    head = g_queue_head;
    next = (head + 1u) & BA_QUEUE_MASK;
    if (next == g_queue_tail)
        return;
    g_queue[head] = cue;
    __sync_synchronize();
    g_queue_head = next;
}

static float clamp_volume(float volume)
{
    if (volume < 0.0f)
        return 0.0f;
    if (volume > 1.0f)
        return 1.0f;
    return volume;
}

void ba_set_master_volume(float volume)
{
    g_master_volume = clamp_volume(volume);
}

void ba_set_sfx_volume(float volume)
{
    g_sfx_volume = clamp_volume(volume);
}

void ba_set_music_volume(float volume)
{
    g_music_volume = clamp_volume(volume);
}

float ba_get_master_volume(void)
{
    return g_master_volume;
}

float ba_get_sfx_volume(void)
{
    return g_sfx_volume;
}

float ba_get_music_volume(void)
{
    return g_music_volume;
}

int ba_ready(void)
{
    return g_audio_ready;
}
