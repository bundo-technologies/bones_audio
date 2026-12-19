# bones_audio

Small, deterministic audio interface for the Stardew Valley PS3 port, now
written in Nim. It replaces the PS3-only `platform/ps3/audio_bridge.c` with a
neutral API, one shared mixer and per-platform device backends, mirroring
`bones_rhi`.

## Design rules

- **One cue table**: the caller registers each clip (index, file) once; the
  mixer loads it. No duplicated tables between the game and the backend.
- **Fixed resources**: bounded voice pool, one music stream, fixed ring
  buffer. No allocation per cue after init, and the audio thread never
  allocates or takes a lock.
- **Compile-time backend**: `-d:bonesAudioNull` selects the headless backend,
  `-d:bonesAudioDesktop` the host device backend; otherwise the PS3 backend is
  used. The mixer is the same in all three.
- **Music decode** runs on the game thread today (ring buffer +
  `audioUpdate`). Moving it to the SPUs is a separate phase (see
  docs/AUDIO_CONTRACT.md).

## Layout

```
bindings/audio.h       public C ABI (ba_*), exported from Nim
src/bones_audio.nim    public API and the ba_* C exports
src/audio_mixer.nim    shared mixer: cues, variants, voices, SPSC queue,
                       music ring, volumes
src/audio_types.nim    fixed limits and shared types
src/audio_mp3.nim      dr_mp3 bindings + Nim streaming/resample/loop
src/audio_thread.nim   OS thread wrapper for the device backends
src/audio_null.nim     headless device
src/audio_desktop.nim  desktop device probe
src/devices/           pulse, alsa, jack, oss, wasapi, directsound, winmm
src/audio_ps3.nim      PS3 cellAudio device
src/ps3/README.md      PS3 backend notes
src/desktop/Makefile   host build + smoke test
src/ps3/Makefile.ps3   host check of the PS3 source
docs/AUDIO_CONTRACT.md
tests/                 t_audio.nim (headless), desktop_smoke.c (device)
```

## Build

```
nimble test                    # headless backend
nimble testdesktop             # desktop backend smoke (SKIP without a device)
make -f src/desktop/Makefile   # just build the desktop backend on the host
make -f src/desktop/Makefile testskip  # CI skip-path check (no device needed)
make -f src/ps3/Makefile.ps3   # nim check of the PS3 device source
```

The desktop backend is built as a self-contained Nim static library: the
vendored `dr_mp3` decoder is compiled from `audio_mp3.nim` itself. That is the
only C left in the project (public domain, extracted from miniaudio 0.11.25
and kept for the planned SPU decode); everything else, including the WAV
reader, the music streaming, the mixer and every device, is Nim.

Besides the cue API, `bones_audio` exposes a clip/voice API (`ba_clip_*`,
`ba_voice_*`) for engine consumers: clips open from a file or raw bytes
(WAV/MP3), voices support gain, pan, loop, pause/resume, seek and position.
The C header is append-only; see docs/AUDIO_CONTRACT.md §7.

The PS3 backend is compiled by the game build with the PSL1GHT toolchain and
its Nim cross configuration. The desktop device probe dlopens its libraries
(PulseAudio, ALSA, JACK on Linux; WASAPI, DirectSound, WinMM on Windows), so
no device development packages are needed to build. Other host systems get the
null device path (`ba_init` returns 0) until a backend is added.
