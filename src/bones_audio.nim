## bones_audio — deterministic audio interface.
##
## The mixer is shared Nim code (audio_mixer); the device is chosen at compile
## time:
##   -d:bonesAudioNull     headless test backend (no device)
##   -d:bonesAudioDesktop  host device backend (PulseAudio/ALSA/JACK/OSS,
##                         WASAPI/DirectSound/WinMM)
##   (neither)             PS3 backend (cellAudio)
##
## This module is also the C ABI boundary: bindings/audio.h declares the ba_*
## entry points and they are exported here from Nim.
##
## See docs/AUDIO_CONTRACT.md for the normative behaviour.

import audio_mixer
export audio_mixer

when defined(bonesAudioNull):
  import audio_null
  proc devOpen(): bool = audio_null.deviceOpen()
  proc devClose() = audio_null.deviceClose()
  proc devName(): string = audio_null.deviceName()
elif defined(bonesAudioDesktop):
  import audio_desktop
  proc devOpen(): bool = audio_desktop.deviceOpen()
  proc devClose() = audio_desktop.deviceClose()
  proc devName(): string = audio_desktop.deviceName()
else:
  import audio_ps3
  proc devOpen(): bool = audio_ps3.deviceOpen()
  proc devClose() = audio_ps3.deviceClose()
  proc devName(): string = audio_ps3.deviceName()

proc audioInit*(root: string): bool =
  ## Starts the device and clears the cue table. A machine without a device is
  ## not an error: this returns false and the game keeps running silently.
  if mixerReady():
    return true
  if not mixerInit(root):
    return false
  if not devOpen():
    mixerShutdown()
    return false
  true

proc audioCue*(index: int, gain: float32, files: openArray[string]): bool =
  mixerCue(index, gain, files)

proc audioPlay*(cue: int) =
  mixerPlay(cue)

proc audioMusic*(name: string) =
  mixerMusic(name)

proc audioUpdate*() =
  mixerUpdate()

proc audioSetMasterVolume*(volume: float) =
  mixerSetMasterVolume(volume)

proc audioSetSfxVolume*(volume: float) =
  mixerSetSfxVolume(volume)

proc audioSetMusicVolume*(volume: float) =
  mixerSetMusicVolume(volume)

proc audioGetMasterVolume*(): float = mixerGetMasterVolume()
proc audioGetSfxVolume*(): float = mixerGetSfxVolume()
proc audioGetMusicVolume*(): float = mixerGetMusicVolume()

proc audioReady*(): bool = mixerReady()

proc audioShutdown*() =
  devClose()
  mixerShutdown()

proc audioStats*(): AudioStats = mixerStats()
proc audioLastError*(): AudioError = mixerLastError()
proc audioCurrentMusic*(): string = mixerCurrentMusic()
proc audioCueFiles*(index: int): seq[string] = mixerCueFiles(index)

proc audioDeviceName*(): string = devName()

# --- clip and voice API ----------------------------------------------------

proc audioClipOpenFile*(path: string): AudioClipId =
  mixerClipOpenFile(path)

proc audioClipOpenMemory*(data: pointer, size: int): AudioClipId =
  mixerClipOpenMemory(data, size)

proc audioClipClose*(clip: AudioClipId) =
  mixerClipClose(clip)

proc audioVoicePlay*(clip: AudioClipId, gain: float32, pan: float32,
                     loop: bool): AudioVoiceId =
  mixerVoicePlay(clip, gain, pan, loop)

proc audioVoiceSetGain*(voice: AudioVoiceId, gain: float32) =
  mixerVoiceSetGain(voice, gain)

proc audioVoiceSetPan*(voice: AudioVoiceId, pan: float32) =
  mixerVoiceSetPan(voice, pan)

proc audioVoiceSetLoop*(voice: AudioVoiceId, loop: bool) =
  mixerVoiceSetLoop(voice, loop)

proc audioVoicePause*(voice: AudioVoiceId) =
  mixerVoicePause(voice)

proc audioVoiceResume*(voice: AudioVoiceId) =
  mixerVoiceResume(voice)

proc audioVoiceStop*(voice: AudioVoiceId) =
  mixerVoiceStop(voice)

proc audioVoiceSeek*(voice: AudioVoiceId, frame: uint32) =
  mixerVoiceSeek(voice, frame)

proc audioVoiceIsPlaying*(voice: AudioVoiceId): bool =
  mixerVoiceIsPlaying(voice)

proc audioVoicePosition*(voice: AudioVoiceId): uint32 =
  mixerVoicePosition(voice)

proc audioVoiceCountActive*(): int =
  mixerVoiceCountActive()

proc audioVoiceActiveId*(slot: int): AudioVoiceId =
  mixerVoiceActiveId(slot)

# --- C ABI (bindings/audio.h) ----------------------------------------------

proc baInit(root: cstring): cint {.exportc: "ba_init", cdecl.} =
  let path = if root.isNil: "" else: $root
  cint(audioInit(path))

proc baCue(index: cint, gain: cfloat,
           files: ptr UncheckedArray[cstring],
           count: cint): cint {.exportc: "ba_cue", cdecl.} =
  if files.isNil or count <= 0:
    return 0
  var names = newSeq[string](int(count))
  for i in 0 ..< int(count):
    names[i] = if files[i].isNil: "" else: $files[i]
  cint(audioCue(int(index), float32(gain), names))

proc baPlay(cue: cint) {.exportc: "ba_play", cdecl.} =
  audioPlay(int(cue))

proc baMusic(name: cstring) {.exportc: "ba_music", cdecl.} =
  audioMusic(if name.isNil: "" else: $name)

proc baUpdate() {.exportc: "ba_update", cdecl.} =
  audioUpdate()

proc baSetMasterVolume(volume: cfloat)
  {.exportc: "ba_set_master_volume", cdecl.} =
  audioSetMasterVolume(float(volume))

proc baSetSfxVolume(volume: cfloat)
  {.exportc: "ba_set_sfx_volume", cdecl.} =
  audioSetSfxVolume(float(volume))

proc baSetMusicVolume(volume: cfloat)
  {.exportc: "ba_set_music_volume", cdecl.} =
  audioSetMusicVolume(float(volume))

proc baGetMasterVolume(): cfloat
  {.exportc: "ba_get_master_volume", cdecl.} =
  cfloat(audioGetMasterVolume())

proc baGetSfxVolume(): cfloat
  {.exportc: "ba_get_sfx_volume", cdecl.} =
  cfloat(audioGetSfxVolume())

proc baGetMusicVolume(): cfloat
  {.exportc: "ba_get_music_volume", cdecl.} =
  cfloat(audioGetMusicVolume())

proc baReady(): cint {.exportc: "ba_ready", cdecl.} =
  cint(if audioReady(): 1 else: 0)

proc baShutdown() {.exportc: "ba_shutdown", cdecl.} =
  audioShutdown()

# --- clip/voice C ABI ------------------------------------------------------

proc baClipOpenFile(path: cstring): cint
  {.exportc: "ba_clip_open_file", cdecl.} =
  if path.isNil:
    return 0
  cint(audioClipOpenFile($path))

proc baClipOpenMemory(data: pointer, size: cint): cint
  {.exportc: "ba_clip_open_memory", cdecl.} =
  if data.isNil or size <= 0:
    return 0
  cint(audioClipOpenMemory(data, int(size)))

proc baClipClose(clip: cint) {.exportc: "ba_clip_close", cdecl.} =
  audioClipClose(int32(clip))

proc baVoicePlay(clip: cint, gain: cfloat, pan: cfloat,
                 loop: cint): cint {.exportc: "ba_voice_play", cdecl.} =
  cint(audioVoicePlay(int32(clip), float32(gain), float32(pan), loop != 0))

proc baVoiceSetGain(voice: cint, gain: cfloat)
  {.exportc: "ba_voice_set_gain", cdecl.} =
  audioVoiceSetGain(int32(voice), float32(gain))

proc baVoiceSetPan(voice: cint, pan: cfloat)
  {.exportc: "ba_voice_set_pan", cdecl.} =
  audioVoiceSetPan(int32(voice), float32(pan))

proc baVoiceSetLoop(voice: cint, loop: cint)
  {.exportc: "ba_voice_set_loop", cdecl.} =
  audioVoiceSetLoop(int32(voice), loop != 0)

proc baVoicePause(voice: cint) {.exportc: "ba_voice_pause", cdecl.} =
  audioVoicePause(int32(voice))

proc baVoiceResume(voice: cint) {.exportc: "ba_voice_resume", cdecl.} =
  audioVoiceResume(int32(voice))

proc baVoiceStop(voice: cint) {.exportc: "ba_voice_stop", cdecl.} =
  audioVoiceStop(int32(voice))

proc baVoiceSeek(voice: cint, frame: cuint)
  {.exportc: "ba_voice_seek", cdecl.} =
  audioVoiceSeek(int32(voice), uint32(frame))

proc baVoiceIsPlaying(voice: cint): cint
  {.exportc: "ba_voice_is_playing", cdecl.} =
  cint(if audioVoiceIsPlaying(int32(voice)): 1 else: 0)

proc baVoicePosition(voice: cint): cuint
  {.exportc: "ba_voice_position", cdecl.} =
  cuint(audioVoicePosition(int32(voice)))

proc baVoiceCountActive(): cint
  {.exportc: "ba_voice_count_active", cdecl.} =
  cint(audioVoiceCountActive())

proc baVoiceActiveId(slot: cint): cint
  {.exportc: "ba_voice_active_id", cdecl.} =
  cint(audioVoiceActiveId(int(slot)))
