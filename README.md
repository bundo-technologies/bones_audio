# bones_audio

Small, deterministic audio interface for the Stardew Valley PS3 port.
It replaces the PS3-only `platform/ps3/audio_bridge.c` with a neutral API and
per-platform backends, mirroring `bones_rhi`.

## Design rules

- **One cue table**: the caller registers each clip (index, file) once; the
  backend loads it. No duplicated tables between the game and the C backend.
- **Fixed resources**: bounded voice pool, one music stream, fixed ring
  buffer. No allocation per cue after init, no GC.
- **Compile-time backend**: `-d:bonesAudioNull` selects the headless backend,
  `-d:bonesAudioDesktop` the host device backend (ALSA/PulseAudio, CoreAudio,
  WASAPI); otherwise the PS3 backend is used.
- **Music decode** runs on the game thread today (ring buffer + `audioUpdate`).
  Moving it to the SPUs is a separate phase (see docs/AUDIO_CONTRACT.md).

## Layout

```
bindings/audio.h    public C ABI (ba_*)
src/bones_audio.nim API and types
src/audio_ps3.nim     PS3 bindings
src/audio_desktop.nim desktop bindings (-d:bonesAudioDesktop)
src/audio_null.nim    headless backend
src/ps3/              C backend (miniaudio cellAudio)
src/desktop/          C backend (miniaudio default device)
docs/AUDIO_CONTRACT.md
tests/                t_audio.nim (headless), desktop_smoke.c (device)
```

## Build

```
nimble test                    # headless backend
nimble testdesktop             # desktop backend smoke (SKIP without a device)
make -f src/desktop/Makefile   # just compile the desktop backend on the host
make -f src/desktop/Makefile testskip  # CI skip-path check (no device needed)
make -f src/ps3/Makefile.ps3   # PPU compile check of the PS3 backend
```

The PS3 backend is compiled by the game build with the PSL1GHT toolchain.
The desktop backend is plain C plus miniaudio (`MINIAUDIO_DIR`, defaulting to
`../../../../sources/miniaudio`).
