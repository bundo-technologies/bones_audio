/*
 * Internal header for the bones_audio desktop (host) backend.
 *
 * The public ABI lives in bindings/audio.h (ba_*). This header only fixes the
 * backend's resource limits so audio.c and a standalone compile check agree on
 * them. Everything is static: cues, variants and voices are bounded and
 * allocated once in ba_init.
 */

#ifndef BA_DESKTOP_AUDIO_H
#define BA_DESKTOP_AUDIO_H

/* Native device format (f32 interleaved stereo at 48 kHz). */
#define BA_AUDIO_RATE 48000
#define BA_AUDIO_CHANNELS 2

/* Upper bounds for the caller-owned cue table. The actual count is whatever
 * the caller registers; memory is allocated for these limits at init. */
#define BA_MAX_CUES 64
#define BA_MAX_VARIANTS 4

/* Fixed voice pool and the game-thread -> audio-callback queue. */
#define BA_MAX_VOICES 24
#define BA_QUEUE_SIZE 64

/* Music stream ring buffer, in stereo frames. */
#define BA_MUSIC_RING_FRAMES 131072u
#define BA_MUSIC_CHUNK_FRAMES 4096u
#define BA_MUSIC_FILL_FRAMES 96000u
#define BA_MUSIC_REFILL_FRAMES 48000u
#define BA_MUSIC_NAME_MAX 64

#define BA_AUDIO_ROOT_MAX 256

#endif /* BA_DESKTOP_AUDIO_H */
