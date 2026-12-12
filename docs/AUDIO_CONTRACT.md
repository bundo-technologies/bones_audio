# bones_audio contract

Normative behaviour. The PS3 port of Stardew Valley is the reference
consumer; every backend must reproduce this so the game sounds the same
everywhere.

## 1. Model

- The caller owns the **cue table**: it registers each cue with
  `ba_cue(index, gain, files, count)` after `ba_init(root)`. `index` is the
  game's cue id, `gain` its per-cue volume and `files` the variants, as names
  under `root` (WAV for effects). A cue with several files plays them
  round-robin, one per `ba_play`.
- Unknown or unregistered cues are ignored by `ba_play`.
- There is exactly **one music stream**; `ba_music(name)` replaces the current
  track (`""`/NULL stops it). Music files live under `root/music`.
- `ba_update()` is called once per game tick and pumps the music ring and the
  voice pool. It must not block.

## 2. Volumes

- `master`, `sfx` and `music` are independent, each clamped to `[0, 1]`.
- The effective gain is `clip * sfx * master` for effects and
  `music * music * master` for the music stream.
- Getters return the last set value.

## 3. Resources (PS3)

| Resource | Value |
| --- | --- |
| Voice pool | fixed, allocated at init |
| Clips | predecoded PCM at init, one buffer per registered cue |
| Music | one streamed decoder + ring buffer |
| Device | miniaudio with the `cellAudio` backend |

No allocation per cue after init. The headless backend records calls only.

## 4. Backends

- **PS3**: `src/ps3/` (fork of the old `platform/ps3/audio_bridge.c`), miniaudio
  with `ma_ps3_cellaudio`; WAV is read explicitly little-endian.
- **Null**: `src/audio_null.nim`, for host tests.
- **Desktop** (later): miniaudio default device (ALSA/Pulse), same API.

## 5. SPU music decode (planned phase)

Today the MP3 stream is decoded on the PPU inside `ba_update`. The planned
phase moves decoding to the SPUs:

- the compressed bitstream lives in a ring in main memory;
- the decoder runs in SPU local store and DMA moves frames/PCM;
- the PPU only enqueues and consumes PCM.

This deliberately breaks the project's "no SPU use" rule; the AGENTS.md
constraint must be updated when the phase lands. Until then the PPU path is
the reference behaviour.

## 6. Diagnostics

- `audioStats()` (headless) reports registered clips and plays; the PS3
  backend may expose the same counters behind a debug build.
- Missing files are non-fatal: the cue stays silent and the boot log records
  the failure once.
