# PS3 backend (C)

Fork of `platform/ps3/audio_bridge.c`, exposed as the bones_audio PS3 backend.
Owner: Arquitetura A.

## Source layout

```
src/ps3/
  audio.c        device, voice pool, cue table, music stream, volumes
  audio.h        internal header
  Makefile.ps3   standalone PPU build check
```

## C ABI (bindings/audio.h)

```
int  ba_init(const char *root);
int  ba_cue(int index, float gain, const char *const *files, int count);
void ba_play(int cue);
void ba_music(const char *name);
void ba_update(void);
void ba_set_master_volume(float);
void ba_set_sfx_volume(float);
void ba_set_music_volume(float);
float ba_get_master_volume(void);
float ba_get_sfx_volume(void);
float ba_get_music_volume(void);
int  ba_ready(void);
void ba_shutdown(void);
```

## What to change from audio_bridge.c

- Remove the built-in cue table: cues arrive through `ba_cue` (file names,
  variants, per-cue gain), so the game's `Sfx` enum and the extracted
  `manifest.json` are the only sources of truth.
- Keep the miniaudio `cellAudio` backend, the voice pool, the music ring
  buffer, the explicit little-endian WAV reader and the per-cue log line for
  missing files.
- Keep the volume curve and defaults (`sfx 0.90`, `music 0.55`, master 1.0).
- `ba_update` must stay non-blocking on the game thread.

## Planned: SPU decode

The MP3 stream is decoded on the PPU today. The SPU phase moves the decoder
into SPU local store with DMA rings; this file stays the consumer.

## Gate

RPCS3: all effects and the seasonal music play, volumes respond, no underruns
in the boot log.
