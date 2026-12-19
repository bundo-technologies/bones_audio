# PS3 backend (Nim, cellAudio)

The PS3 device backend lives in `src/audio_ps3.nim`: direct bindings to
`cellAudioInit`/`cellAudioPortOpen`/`cellAudioPortStart`, the notify event
queue, and one PPU thread that fills the port blocks from the shared mixer.
The mixer itself is `src/audio_mixer.nim`, shared with every other backend.

## Source layout

```
src/audio_ps3.nim     cellAudio bindings + device thread
src/audio_mixer.nim   shared mixer (cues, voices, queue, music ring, volumes)
src/ps3/Makefile.ps3  host `nim check` of the PS3 path
```

## C ABI (bindings/audio.h)

The ABI is unchanged and is exported from Nim (`{.exportc, cdecl.}` in
`src/bones_audio.nim`):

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

## Building for the PS3

The PPU build is driven by the game's PSL1GHT Nim cross configuration and
links `-laudio -lsysutil` (cellAudio and the event queue). This repository
does not carry the PS3DEV toolchain, so `make -f src/ps3/Makefile.ps3` only
runs `nim check` on the device source.

The port struct layouts (`CellAudioPortParam`, `CellAudioPortConfig`) mirror
the PS3 headers; they are unverified without the SDK and must be rechecked on
the first real PPU build. The atomics come from Nim's `std/atomics`, which
lowers to GCC `__atomic_*` builtins: the PSL1GHT toolchain must be GCC 4.7 or
newer (it is in current ps3dev releases).

## SPU decode (planned)

The MP3 decode currently runs on the PPU in `ba_update`. The vendored dr_mp3
decoder stays ready for the SPU phase described in docs/AUDIO_CONTRACT.md.
