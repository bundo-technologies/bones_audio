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
- Registering the same `index` again replaces its clips and gain.
- Unknown or unregistered cues are ignored by `ba_play`.
- There is exactly **one music stream**; `ba_music(name)` replaces the current
  track (`""`/NULL stops it). Music files live under `root/music` as
  `<name>.mp3`.
- `ba_update()` is called once per game tick and pumps the music ring and the
  voice pool. It must not block.

## 1.1 Limits

| Limit | Value |
| --- | --- |
| Cues (`index` range) | 0 .. 63 (`BA_MAX_CUES`) |
| Variants per cue | 4 (`BA_MAX_VARIANTS`); extras are dropped with a log line |
| Simultaneous voices | 24; the oldest voice is reused when full |
| Pending play queue | 64 entries; overflow drops the play |

Registration beyond a limit is rejected or capped and logged, never silently
resized. The cue table is allocated once in `ba_init` at these limits.

## 2. Volumes

- `master`, `sfx` and `music` are independent, each clamped to `[0, 1]`.
- Defaults are `master 1.0`, `sfx 0.90`, `music 0.55`.
- The effective gain is `clipGain * sfx * master` for effects (where
  `clipGain` is the cue's gain) and `clip * music * master` for the music
  stream.
- Getters return the last set value.

## 3. Resources (PS3)

| Resource | Value |
| --- | --- |
| Voice pool | fixed, allocated at init |
| Clips | predecoded PCM at init, one buffer per registered cue |
| Music | one streamed decoder + ring buffer |
| Device | miniaudio with the `cellAudio` backend (desktop: default host device) |

No allocation per cue after init. The headless backend records calls only.

## 4. Backends

- **PS3** (default): `src/ps3/`, miniaudio with `ma_ps3_cellaudio`; WAV is
  read explicitly little-endian. Bindings in `src/audio_ps3.nim`.
- **Desktop** (`-d:bonesAudioDesktop`): `src/desktop/`, a fork of the PS3
  backend whose only difference is the device: miniaudio's default backend
  (ALSA/PulseAudio on Linux, CoreAudio on macOS, WASAPI on Windows). Same
  mixer, same limits, same little-endian WAV reader. Bindings in
  `src/audio_desktop.nim`.
- **Null** (`-d:bonesAudioNull`): `src/audio_null.nim`, for host tests; no
  device and no file IO.

A machine without a sound device is not an error: the desktop smoke test
(`make -f src/desktop/Makefile test`) exits 77 and the harness reports SKIP.
`ba_init` returns 0 when no device can be opened, so the game keeps running
silently.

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
