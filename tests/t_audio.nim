## Headless checks for bones_audio: cue registration (name, variants and
## per-cue gain), playback counting, music state, volume clamping, and the
## clip/voice API driven through the mixer without a device.

import std/os
import bones_audio

doAssert not audioReady()

doAssert audioInit("assets/audio")
doAssert audioReady()

# The caller owns the cue table: id, per-cue gain, variant files.
doAssert audioCue(0, 0.80, ["coin.wav"])
doAssert audioCue(3, 0.86, ["wateringCan_0.wav", "wateringCan_1.wav",
                            "wateringCan_2.wav"])
doAssert audioStats().cues == 4              # indices 0..3, gaps stay empty
doAssert audioCueFiles(3).len == 3
doAssert audioCueFiles(1).len == 0

# Unknown, empty or unregistered cues are ignored.
audioPlay(0)
audioPlay(1)
audioPlay(9)
doAssert audioStats().plays == 1

# A cue needs at least one file.
doAssert not audioCue(5, 1.0, [])

# Music state replaces the current track.
audioMusic("spring1")
doAssert audioCurrentMusic() == "spring1"
audioMusic("")
doAssert audioCurrentMusic() == ""

# Volumes clamp to [0, 1].
audioSetMasterVolume(2.5)
doAssert audioGetMasterVolume() == 1.0
audioSetSfxVolume(-1.0)
doAssert audioGetSfxVolume() == 0.0
audioSetMusicVolume(0.5)
doAssert audioGetMusicVolume() == 0.5
audioSetSfxVolume(0.9)

# --- clip/voice API --------------------------------------------------------

proc putU16(s: var string, v: uint16) =
  s.add char(v and 0xff)
  s.add char((v shr 8) and 0xff)

proc putU32(s: var string, v: uint32) =
  s.add char(v and 0xff)
  s.add char((v shr 8) and 0xff)
  s.add char((v shr 16) and 0xff)
  s.add char((v shr 24) and 0xff)

proc makeWav(frames: int): string =
  let dataSize = uint32(frames * AudioChannels * 2)
  result = "RIFF"
  result.putU32(36 + dataSize)
  result.add "WAVE"
  result.add "fmt "
  result.putU32(16)
  result.putU16(1)
  result.putU16(uint16(AudioChannels))
  result.putU32(uint32(AudioRate))
  result.putU32(uint32(AudioRate * AudioChannels * 2))
  result.putU16(uint16(AudioChannels * 2))
  result.putU16(16)
  result.add "data"
  result.putU32(dataSize)
  for i in 0 ..< frames:
    let sample = uint16(16384)
    result.putU16(sample)
    result.putU16(sample)

var wav = makeWav(100)
var mix: array[64 * AudioChannels, float32]

# Garbage is rejected, memory WAV is accepted.
doAssert audioClipOpenMemory(addr wav[0], 8) == 0
let clip = audioClipOpenMemory(addr wav[0], wav.len)
doAssert clip > 0

let voice = audioVoicePlay(clip, 1.0'f32, 0.0'f32, false)
doAssert voice > 0
doAssert audioVoiceIsPlaying(voice)
doAssert audioVoiceCountActive() == 1
doAssert audioVoiceActiveId(0) == voice

mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 64)
doAssert audioVoicePosition(voice) == 64
var energy = 0.0
for sample in mix:
  energy += abs(sample)
doAssert energy > 0.0

# Pause freezes the position; resume lets it advance again.
audioVoicePause(voice)
doAssert not audioVoiceIsPlaying(voice)
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 64)
doAssert audioVoicePosition(voice) == 64
audioVoiceResume(voice)

# Seek is applied at the next render.
audioVoiceSeek(voice, 10)
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 64)
doAssert audioVoicePosition(voice) == 74

# Loop keeps the 100-frame clip alive and wraps the position.
audioVoiceSetLoop(voice, true)
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 64)
doAssert audioVoicePosition(voice) == 38
doAssert audioVoiceIsPlaying(voice)

# Gain and pan are clamped and accepted.
audioVoiceSetGain(voice, 2.0)
audioVoiceSetPan(voice, -2.0)

audioVoiceStop(voice)
doAssert not audioVoiceIsPlaying(voice)
doAssert audioVoiceCountActive() == 0
doAssert audioVoiceActiveId(0) == 0

# File form of clip open.
let path = getTempDir() / "ba_t_audio_clip.wav"
writeFile(path, wav)
let fileClip = audioClipOpenFile(path)
doAssert fileClip > 0
audioClipClose(fileClip)
removeFile(path)

# Closing a clip stops its voices, and reopening yields a fresh id.
let clipA = audioClipOpenMemory(addr wav[0], wav.len)
let voiceA = audioVoicePlay(clipA, 1.0'f32, 0.0'f32, true)
doAssert voiceA > 0
audioClipClose(clipA)
doAssert not audioVoiceIsPlaying(voiceA)
doAssert audioVoiceCountActive() == 0
let clipB = audioClipOpenMemory(addr wav[0], wav.len)
doAssert clipB > 0
doAssert clipB != clipA
audioClipClose(clipB)

audioClipClose(clip)

audioShutdown()
doAssert not audioReady()

echo "bones_audio: headless checks OK"
