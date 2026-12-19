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
| Clips | 64 (`BA_MAX_CLIPS`) |
| Clip voices | 32 (`BA_MAX_CLIP_VOICES`); `ba_voice_play` returns 0 when full |

Registration beyond a limit is rejected or capped and logged, never silently
resized. The cue table is allocated once in `ba_init` at these limits.

## 2. Volumes

- `master`, `sfx` and `music` are independent, each clamped to `[0, 1]`.
- Defaults are `master 1.0`, `sfx 0.90`, `music 0.55`.
- The effective gain is `clipGain * sfx * master` for effects (where
  `clipGain` is the cue's gain) and `clip * music * master` for the music
  stream.
- Getters return the last set value.

## 3. Resources

| Resource | Value |
| --- | --- |
| Voice pool | fixed, allocated at init |
| Clips | predecoded PCM at init, one buffer per registered cue |
| Music | one streamed dr_mp3 decoder + ring buffer |
| Device | Nim backend: cellAudio (PS3), PulseAudio/ALSA/JACK/OSS (Linux), WASAPI/DirectSound/WinMM (Windows), null (tests) |

No allocation per cue after init, and no allocation on the audio thread. The
headless backend records calls only. The public C ABI (`bindings/audio.h`,
`ba_*`) is exported from Nim with `{.exportc, cdecl.}`; the ABI itself is
unchanged.

## 4. Backends

All backends share one mixer written in Nim (`src/audio_mixer.nim`): cue
table, variant round-robin, fixed voice pool, SPSC play queue, music ring and
volumes. A device backend only opens the hardware and calls the mixer from its
callback/thread.

- **PS3** (default): `src/audio_ps3.nim`, direct cellAudio bindings
  (`cellAudioInit`, `cellAudioPortOpen/Start`, notify event queue) and one PPU
  thread filling the port blocks.
- **Desktop** (`-d:bonesAudioDesktop`): `src/audio_desktop.nim` probes the
  devices in a documented order and keeps the first that opens:
  - Linux: PulseAudio, ALSA, JACK, OSS;
  - Windows: WASAPI, DirectSound, WinMM.

  Libraries are loaded dynamically (`dlopen` / `LoadLibrary`), so the build
  needs no device development packages. `BA_AUDIO_DEVICE=<name>` restricts the
  probe to one backend for tests.
- **Null** (`-d:bonesAudioNull`): `src/audio_null.nim`, for host tests; no
  device and no file IO.

Music is decoded by the vendored dr_mp3 core in `tools/spu_bench/common`; the
streaming (seek/loop/refill), channel conversion and resampling to 48 kHz are
Nim (`src/audio_mp3.nim`).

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

- `audioStats()` reports registered clips and plays from the shared mixer;
  the null backend also keeps the caller's file names for tests.
- `audioDeviceName()` reports the backend that actually opened.
- Missing files are non-fatal: the cue stays silent and the boot log records
  the failure once.

## 7. Clips and voices

The voice API is layered over the same mixer as the cue table; both run
together.

- **Clips** are opened from a file or from raw bytes (`ba_clip_open_file`,
  `ba_clip_open_memory`) and are identified by an opaque `int > 0`. The format
  is detected from the bytes: RIFF/WAVE (16-bit PCM, mono or stereo, resampled
  to 48 kHz) or MP3. The whole clip is decoded at open time; the memory form
  only needs the caller's buffer valid during the call. `ba_clip_close` frees
  it and stops every voice using it. Ids carry a generation, so a stale id is
  rejected instead of hitting a reused slot.
- **Voices** start a clip with `ba_voice_play(clip, gain, pan, loop)` and get
  their own opaque id. `gain` is linear and clamped to `[0, 1]`; `pan` is
  `-1` (left) .. `1` (right), clamped, and applied as a linear balance.
  `loop != 0` restarts the clip at its end.
- While a voice runs: `ba_voice_set_gain/pan/loop`, `ba_voice_pause/resume`,
  `ba_voice_stop`, `ba_voice_seek(frame)` (applied at the next render
  quantum), `ba_voice_is_playing` (active and not paused) and
  `ba_voice_position` (frames). `ba_voice_count_active` and
  `ba_voice_active_id(slot)` let the editor enumerate voices; previewing with
  the game stopped is engine logic.
- **Volumes**: clip voices use `gain * sfx * master`; the music stream keeps
  `music * master`. All getters/setters are unchanged.
- **Limits**: 64 clips and 32 clip voices, fixed at init. When the voice pool
  is full `ba_voice_play` returns 0 (it never steals a voice).
- **Threading**: the audio thread never allocates. Clip samples are only freed
  by the game thread after the current render finishes (a close during a
  render is deferred to the next `ba_update`/API call).
- **Null backend**: same API and same decoding, so tests can drive clips and
  voices without a device; the cue path stays file-free as before.

Multiple long music streams (`AudioClipStream` per source) are not part of
this API. The single `ba_music` stream remains: supporting N streaming
decoders needs a decoder pool and one ring per stream, while clips above are
fully decoded and meant for short/medium assets. That is the documented gap.
