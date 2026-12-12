# bones_audio

Small, deterministic audio interface for the Stardew Valley PS3 port.
It replaces the PS3-only `platform/ps3/audio_bridge.c` with a neutral API and
per-platform backends, mirroring `bones_rhi`.

## Design rules

- **One cue table**: the caller registers each clip (index, file) once; the
  backend loads it. No duplicated tables between the game and the C backend.
- **Fixed resources**: bounded voice pool, one music stream, fixed ring
  buffer. No allocation per cue after init, no GC.
- **Compile-time backend**: `-d:bonesAudioNull` selects the headless backend;
  otherwise the PS3 backend is used.
- **Music decode** runs on the game thread today (ring buffer + `audioUpdate`).
  Moving it to the SPUs is a separate phase (see docs/AUDIO_CONTRACT.md).

## Layout

```
bindings/audio.h    public C ABI (ba_*)
src/bones_audio.nim API and types
src/audio_null.nim  headless backend
src/audio_ps3.nim   PS3 bindings
src/ps3/            C backend (miniaudio cellAudio)
docs/AUDIO_CONTRACT.md
tests/
```

## Build

```
nimble test              # headless backend
```

The PS3 backend is compiled by the game build with the PSL1GHT toolchain.
