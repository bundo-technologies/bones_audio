## Music decoder wrapper.
##
## The only C code left in bones_audio is the vendored dr_mp3 decoder in
## tools/spu_bench/common (public domain, kept untouched for the planned SPU
## decode). This module binds its streaming entry points and implements in Nim
## everything around them: the ring/refill policy lives in audio_mixer, and
## here we handle seek-to-start looping, mono/stereo conversion and linear
## resampling to the mixer format (48 kHz stereo f32).

import std/strutils
import audio_types

## The vendored dr_mp3 decoder is the only C left in the project. The build
## files compile tools/spu_bench/common/dr_mp3.c next to this module; here we
## only need its header on the include path.
const
  sourcePath = currentSourcePath()
  sourceSep = max(sourcePath.rfind('/'), sourcePath.rfind('\\'))
  drMp3Dir = sourcePath[0 ..< sourceSep] & "/../tools/spu_bench/common"
{.passC: "-I" & drMp3Dir.}

const
  DrMp3Header = "dr_mp3.h"
  DrMp3StoreBytes = 64 * 1024   ## sizeof(drmp3) is ~32 KiB on 64-bit hosts

type
  DrMp3 {.importc: "drmp3", header: DrMp3Header, incompleteStruct.} = object

proc drmp3InitFile(decoder: ptr DrMp3, path: cstring,
                   callbacks: pointer): cint
  {.importc: "drmp3_init_file", header: DrMp3Header, cdecl.}
proc drmp3ReadPcmFramesF32(decoder: ptr DrMp3, frames: uint64,
                          pcmOut: ptr float32): uint64
  {.importc: "drmp3_read_pcm_frames_f32", header: DrMp3Header, cdecl.}
proc drmp3SeekToPcmFrame(decoder: ptr DrMp3, frameIndex: uint64): cint
  {.importc: "drmp3_seek_to_pcm_frame", header: DrMp3Header, cdecl.}
proc drmp3Uninit(decoder: ptr DrMp3)
  {.importc: "drmp3_uninit", header: DrMp3Header, cdecl.}

var
  decoderStore: array[DrMp3StoreBytes div sizeof(uint64), uint64]
  decoder: ptr DrMp3
  decoderReady: bool

  sourceRate: int
  sourceChannels: int
  resampleRatio: float64       ## source frames consumed per output frame

  ## Decoded source frames not yet consumed, plus the fractional cursor.
  pcmBuf: array[(MusicChunkFrames + 64) * AudioChannels, float32]
  pcmLen: int
  pcmPos: float64

  nativeBuf: array[MusicChunkFrames * AudioChannels, float32]

proc decoderPtr(): ptr DrMp3 =
  cast[ptr DrMp3](addr decoderStore[0])

## Minimal MP3 frame-header scan: skips ID3v2 and reads the first valid frame.
## This is only used to learn the source rate/channel count; dr_mp3 does the
## actual decoding and stream bookkeeping.
proc mp3Info(path: string, rate: var int, channels: var int): bool =
  var head = newString(64 * 1024)
  var file: File
  if not open(file, path, fmRead):
    return false
  let got = readBuffer(file, addr head[0], head.len)
  close(file)
  if got < 4:
    return false

  proc at(i: int): uint8 = uint8(ord(head[i]))

  var offset = 0
  if got >= 10 and head[0] == 'I' and head[1] == 'D' and head[2] == '3':
    let size = (int(at(6) and 0x7f) shl 21) or
               (int(at(7) and 0x7f) shl 14) or
               (int(at(8) and 0x7f) shl 7) or
               int(at(9) and 0x7f)
    offset = 10 + size
    if (at(5) and 0x10) != 0:      # ID3v2 footer
      offset += 10

  var i = offset
  while i + 4 <= got:
    let b1 = at(i + 1)
    if at(i) != 0xff or (b1 and 0xe0) != 0xe0:
      inc i
      continue
    let version = (b1 shr 3) and 3     # 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5
    let layer = (b1 shr 1) and 3       # 1 = Layer III
    let b2 = at(i + 2)
    let bitrateIndex = b2 shr 4
    let rateIndex = (b2 shr 2) and 3
    if version == 1 or layer != 1 or bitrateIndex == 0 or
       bitrateIndex == 15 or rateIndex == 3:
      inc i
      continue
    const
      mpeg1 = [44100, 48000, 32000]
      mpeg2 = [22050, 24000, 16000]
    rate = if version == 3: mpeg1[rateIndex]
           elif version == 2: mpeg2[rateIndex]
           else: mpeg2[rateIndex] div 2
    channels = if ((at(i + 3) shr 6) and 3) == 3: 1 else: 2
    return true
  false

proc mp3Close*() =
  if decoderReady:
    drmp3Uninit(decoder)
  decoderReady = false
  decoder = nil
  pcmLen = 0
  pcmPos = 0.0

proc mp3Open*(path: string): bool =
  mp3Close()
  if drmp3InitFile(decoderPtr(), path.cstring, nil) == 0:
    return false
  decoder = decoderPtr()
  if not mp3Info(path, sourceRate, sourceChannels):
    sourceRate = AudioRate
    sourceChannels = 2
  resampleRatio = float64(sourceRate) / float64(AudioRate)
  pcmLen = 0
  pcmPos = 0.0
  decoderReady = true
  true

proc mp3Ready*(): bool = decoderReady

## Diagnostics for tests: the rate/channel count parsed from the stream header.
proc mp3SourceRate*(): int = sourceRate
proc mp3SourceChannels*(): int = sourceChannels

proc compact() =
  let drop = int(pcmPos)
  if drop <= 0:
    return
  let remaining = pcmLen - drop
  if remaining > 0:
    moveMem(addr pcmBuf[0], addr pcmBuf[drop * AudioChannels],
            remaining * AudioChannels * sizeof(float32))
  pcmLen = remaining
  pcmPos -= float64(drop)

proc decodeChunk(): int =
  let framesRead = int(drmp3ReadPcmFramesF32(decoder,
    uint64(MusicChunkFrames), addr nativeBuf[0]))
  if framesRead <= 0:
    return 0
  if pcmLen + framesRead > MusicChunkFrames + 64:
    return 0
  for frame in 0 ..< framesRead:
    let dst = (pcmLen + frame) * AudioChannels
    if sourceChannels <= 1:
      let sample = nativeBuf[frame]
      pcmBuf[dst] = sample
      pcmBuf[dst + 1] = sample
    else:
      pcmBuf[dst] = nativeBuf[frame * 2]
      pcmBuf[dst + 1] = nativeBuf[frame * 2 + 1]
  pcmLen += framesRead
  framesRead

proc seekStart(): bool =
  if drmp3SeekToPcmFrame(decoder, 0) == 0:
    return false
  pcmLen = 0
  pcmPos = 0.0
  true

## Fills `dest` with at most `frames` stereo frames at the mixer rate. The
## stream loops: end of file seeks back to frame 0. Returns the frames written.
proc mp3Read*(dest: ptr UncheckedArray[float32], frames: uint32): uint32 =
  if not decoderReady:
    return 0
  var produced = 0'u32
  var eofSeeks = 0
  while produced < frames:
    if pcmPos + 1.0 < float64(pcmLen):
      let index = int(pcmPos)
      let fraction = float32(pcmPos - float64(index))
      let l0 = pcmBuf[index * AudioChannels]
      let r0 = pcmBuf[index * AudioChannels + 1]
      let l1 = pcmBuf[(index + 1) * AudioChannels]
      let r1 = pcmBuf[(index + 1) * AudioChannels + 1]
      dest[int(produced) * AudioChannels] = l0 + (l1 - l0) * fraction
      dest[int(produced) * AudioChannels + 1] = r0 + (r1 - r0) * fraction
      inc produced
      pcmPos += resampleRatio
      continue
    compact()
    if decodeChunk() == 0:
      inc eofSeeks
      if eofSeeks > 1 or not seekStart():
        break
    else:
      eofSeeks = 0
  produced
