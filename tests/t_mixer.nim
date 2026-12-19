## Mixer checks on the host: WAV parsing, linear resampling, voice lifetime,
## the play queue and the s16 conversion used by the devices. No device is
## opened; the mixer is driven directly.

import std/[math, os]
import audio_mixer

proc putU16(s: var string, v: uint16) =
  s.add char(v and 0xff)
  s.add char((v shr 8) and 0xff)

proc putU32(s: var string, v: uint32) =
  s.add char(v and 0xff)
  s.add char((v shr 8) and 0xff)
  s.add char((v shr 16) and 0xff)
  s.add char((v shr 24) and 0xff)

proc writeTone(path: string, rate: int, frames: int) =
  let dataSize = uint32(frames * AudioChannels * 2)
  var bytes = "RIFF"
  bytes.putU32(36 + dataSize)
  bytes.add "WAVE"
  bytes.add "fmt "
  bytes.putU32(16)
  bytes.putU16(1)                       # PCM
  bytes.putU16(uint16(AudioChannels))
  bytes.putU32(uint32(rate))
  bytes.putU32(uint32(rate * AudioChannels * 2))
  bytes.putU16(uint16(AudioChannels * 2))
  bytes.putU16(16)
  bytes.add "data"
  bytes.putU32(dataSize)
  for i in 0 ..< frames:
    let sample = int16(sin(2.0 * PI * 440.0 * float(i) / float(rate)) *
                       12000.0)
    bytes.putU16(cast[uint16](sample))
    bytes.putU16(cast[uint16](sample))
  writeFile(path, bytes)

proc energy(buffer: openArray[float32]): float =
  for sample in buffer:
    result += abs(sample)

let dir = getTempDir() / "ba_mixer_test"
createDir(dir)
writeTone(dir / "tone48.wav", AudioRate, 480)
writeTone(dir / "tone24.wav", AudioRate div 2, 240)

doAssert mixerInit(dir)
doAssert mixerReady()

var mix: array[256 * AudioChannels, float32]

# 48 kHz clip: 480 frames, so two 256-frame renders then silence.
doAssert mixerCue(0, 1.0'f32, ["tone48.wav"])
mixerPlay(0)
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)
doAssert energy(mix) > 0.0
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)
doAssert energy(mix) == 0.0

# 24 kHz clip of 240 frames must resample to 480 mixer frames.
doAssert mixerCue(1, 1.0'f32, ["tone24.wav"])
mixerPlay(1)
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)
doAssert energy(mix) > 0.0
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)
doAssert energy(mix) > 0.0
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)
doAssert energy(mix) == 0.0

# s16 device path: same tone, converted.
doAssert mixerCue(2, 1.0'f32, ["tone48.wav"])
mixerPlay(2)
var mix16: array[256 * AudioChannels, int16]
mixerRenderS16(cast[ptr UncheckedArray[int16]](addr mix16[0]), 256)
var s16Energy = 0
for sample in mix16:
  s16Energy += abs(int(sample))
doAssert s16Energy > 0

# Missing files are non-fatal, and re-registration replaces the clip.
doAssert not mixerCue(3, 1.0'f32, ["missing.wav"])
doAssert mixerCue(0, 1.0'f32, ["tone48.wav"])
mixerPlay(0)
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)
doAssert energy(mix) > 0.0

# Drain the cue voices before checking a clip voice in isolation.
for i in 0 ..< 4:
  mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)

# Clip voice pan: hard left silences the right channel and vice versa.
let clip = mixerClipOpenFile(dir / "tone48.wav")
doAssert clip > 0
let voice = mixerVoicePlay(clip, 1.0'f32, -1.0'f32, false)
doAssert voice > 0
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)
var left = 0.0
var right = 0.0
for frame in 0 ..< 256:
  left += abs(mix[frame * AudioChannels])
  right += abs(mix[frame * AudioChannels + 1])
doAssert left > 0.0 and right == 0.0

mixerVoiceSetPan(voice, 1.0'f32)
mixerVoiceSeek(voice, 0)
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 256)
left = 0.0
right = 0.0
for frame in 0 ..< 256:
  left += abs(mix[frame * AudioChannels])
  right += abs(mix[frame * AudioChannels + 1])
doAssert left == 0.0 and right > 0.0
mixerVoiceStop(voice)
mixerClipClose(clip)

# Volumes clamp to [0, 1].
mixerSetMasterVolume(2.0)
doAssert mixerGetMasterVolume() == 1.0
mixerSetSfxVolume(-1.0)
doAssert mixerGetSfxVolume() == 0.0

doAssert mixerStats().plays == 4

mixerShutdown()
doAssert not mixerReady()
removeDir(dir)
echo "bones_audio: mixer checks OK"
