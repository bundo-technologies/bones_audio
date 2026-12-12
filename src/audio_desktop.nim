## Desktop backend bindings for the C implementation in `src/desktop/`.
## Selected with `-d:bonesAudioDesktop`. Bindings carry a `c` prefix because
## Nim ignores underscores and case, so `ba_init` and a `baInit` wrapper would
## be the same identifier.

proc cBaInit(root: cstring): cint {.importc: "ba_init", cdecl.}
proc cBaCue(index: cint, gain: cfloat, files: ptr cstring,
            count: cint): cint {.importc: "ba_cue", cdecl.}
proc cBaPlay(cue: cint) {.importc: "ba_play", cdecl.}
proc cBaMusic(name: cstring) {.importc: "ba_music", cdecl.}
proc cBaUpdate() {.importc: "ba_update", cdecl.}
proc cBaSetMasterVolume(volume: cfloat) {.importc: "ba_set_master_volume", cdecl.}
proc cBaSetSfxVolume(volume: cfloat) {.importc: "ba_set_sfx_volume", cdecl.}
proc cBaSetMusicVolume(volume: cfloat) {.importc: "ba_set_music_volume", cdecl.}
proc cBaGetMasterVolume(): cfloat {.importc: "ba_get_master_volume", cdecl.}
proc cBaGetSfxVolume(): cfloat {.importc: "ba_get_sfx_volume", cdecl.}
proc cBaGetMusicVolume(): cfloat {.importc: "ba_get_music_volume", cdecl.}
proc cBaReady(): cint {.importc: "ba_ready", cdecl.}
proc cBaShutdown() {.importc: "ba_shutdown", cdecl.}

## Registration happens once at boot, so building the temporary cstring array
## here is the only allocation this backend performs.
var cueFiles: seq[seq[cstring]]

proc audioInit*(root: string): bool =
  cueFiles = newSeq[seq[cstring]]()
  cBaInit(root.cstring) != 0

proc audioCue*(index: int, gain: float32, files: openArray[string]): bool =
  if index < 0 or files.len == 0:
    return false
  while cueFiles.len <= index:
    cueFiles.add @[]
  var names = newSeq[cstring](files.len)
  for i in 0 ..< files.len:
    names[i] = files[i].cstring
  cueFiles[index] = names
  cBaCue(cint(index), cfloat(gain), names[0].addr, cint(names.len)) != 0

proc audioPlay*(cue: int) =
  cBaPlay(cint(cue))

proc audioMusic*(name: string) =
  cBaMusic(name.cstring)

proc audioUpdate*() =
  cBaUpdate()

proc audioSetMasterVolume*(volume: float) =
  cBaSetMasterVolume(cfloat(volume))

proc audioSetSfxVolume*(volume: float) =
  cBaSetSfxVolume(cfloat(volume))

proc audioSetMusicVolume*(volume: float) =
  cBaSetMusicVolume(cfloat(volume))

proc audioGetMasterVolume*(): float = float(cBaGetMasterVolume())
proc audioGetSfxVolume*(): float = float(cBaGetSfxVolume())
proc audioGetMusicVolume*(): float = float(cBaGetMusicVolume())

proc audioReady*(): bool = cBaReady() != 0

proc audioShutdown*() =
  cBaShutdown()
  cueFiles = @[]
