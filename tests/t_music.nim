## Music-stream checks: dr_mp3 streaming through the Nim ring, header parsing
## and loop-at-EOF. Generates its MP3 with ffmpeg/lame; skips cleanly when no
## encoder is installed.

import std/[os, osproc, math, strutils]
import audio_mixer, audio_mp3

proc putU16(s: var string, v: uint16) =
  s.add char(v and 0xff)
  s.add char((v shr 8) and 0xff)

proc putU32(s: var string, v: uint32) =
  s.add char(v and 0xff)
  s.add char((v shr 8) and 0xff)
  s.add char((v shr 16) and 0xff)
  s.add char((v shr 24) and 0xff)

proc writeTone(path: string, rate, frames: int) =
  let dataSize = uint32(frames * AudioChannels * 2)
  var bytes = "RIFF"
  bytes.putU32(36 + dataSize)
  bytes.add "WAVE"
  bytes.add "fmt "
  bytes.putU32(16)
  bytes.putU16(1)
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

let dir = getTempDir() / "ba_music_test"
removeDir(dir)
createDir(dir / "music")
writeTone(dir / "tone.wav", AudioRate, AudioRate)

let encoder = findExe("ffmpeg")
if encoder.len == 0:
  echo "bones_audio: music checks SKIP (no ffmpeg)"
  removeDir(dir)
  quit(0)

let mp3Path = dir / "music" / "test.mp3"
doAssert execCmd(quoteShell(encoder) & " -y -loglevel error -i " &
  quoteShell(dir / "tone.wav") & " -ar 44100 -ac 2 -codec:a libmp3lame " &
  quoteShell(mp3Path)) == 0
doAssert fileExists(mp3Path)

doAssert mixerInit(dir)
mixerMusic("test")
doAssert mixerCurrentMusic() == "test"
doAssert mp3Ready()
# The header scan must recover the real source format: 44.1 kHz stereo.
doAssert mp3SourceRate() == 44100
doAssert mp3SourceChannels() == 2

var mix: array[2048 * AudioChannels, float32]
var lastEnergy = 0.0
# ~3 s of audio from a 1 s track: proves the stream loops at EOF and that the
# ring keeps being refilled by mixerUpdate.
for chunk in 0 ..< 70:
  mixerUpdate()
  mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 2048)
  lastEnergy = energy(mix)
doAssert lastEnergy > 0.0

mixerMusic("")
doAssert mixerCurrentMusic() == ""

# MP3 clips decode fully (file and memory forms) and play through the voice
# API while the music stream is idle.
let clipFromFile = mixerClipOpenFile(mp3Path)
doAssert clipFromFile > 0
let voiceFromFile = mixerVoicePlay(clipFromFile, 1.0'f32, 0.0'f32, false)
doAssert voiceFromFile > 0
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 2048)
doAssert mixerVoicePosition(voiceFromFile) == 2048
doAssert energy(mix) > 0.0
mixerVoiceStop(voiceFromFile)
mixerClipClose(clipFromFile)

var mp3Bytes = readFile(mp3Path)
let clipFromMemory = mixerClipOpenMemory(addr mp3Bytes[0], mp3Bytes.len)
doAssert clipFromMemory > 0
let voiceFromMemory = mixerVoicePlay(clipFromMemory, 1.0'f32, 0.0'f32, true)
doAssert voiceFromMemory > 0
mixerRender(cast[ptr UncheckedArray[float32]](addr mix[0]), 2048)
mixerVoiceStop(voiceFromMemory)
mixerClipClose(clipFromMemory)

mixerShutdown()
removeDir(dir)
echo "bones_audio: music checks OK"
