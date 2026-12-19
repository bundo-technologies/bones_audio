## MP3 decoder wrapper.
##
## The only C code left in bones_audio is the vendored dr_mp3 decoder in
## tools/spu_bench/common (public domain, kept untouched for the planned SPU
## decode). This module binds its streaming entry points and implements in Nim
## everything around them: the ring/refill policy lives in audio_mixer, and
## here we handle seek-to-start looping, mono/stereo conversion and linear
## resampling to the mixer format (48 kHz stereo f32).

import std/strutils
import audio_types

## Self-contained build: the decoder is compiled into this module, so a Nim
## static library already contains it and consumers never compile dr_mp3.c.
## Paths are normalized to '/' because this must also resolve when the target
## OS (e.g. --os:windows for a cross check) differs from the host.
const
  sourcePath = currentSourcePath()
  sourceSep = max(sourcePath.rfind('/'), sourcePath.rfind('\\'))
  drMp3Dir = (sourcePath[0 ..< sourceSep] &
              "/../tools/spu_bench/common").replace('\\', '/')
  drMp3Source = drMp3Dir & "/dr_mp3.c"
{.passC: "-I" & drMp3Dir.}
{.compile: drMp3Source.}

const
  DrMp3Header = "dr_mp3.h"
  DrMp3StoreBytes = 64 * 1024   ## sizeof(drmp3) is ~32 KiB on 64-bit hosts

type
  DrMp3 {.importc: "drmp3", header: DrMp3Header, incompleteStruct.} = object

proc drmp3InitFile(decoder: ptr DrMp3, path: cstring,
                   callbacks: pointer): cint
  {.importc: "drmp3_init_file", header: DrMp3Header, cdecl.}
proc drmp3InitMemory(decoder: ptr DrMp3, data: pointer, dataSize: csize_t,
                     callbacks: pointer): cint
  {.importc: "drmp3_init_memory", header: DrMp3Header, cdecl.}
proc drmp3ReadPcmFramesF32(decoder: ptr DrMp3, frames: uint64,
                          pcmOut: ptr float32): uint64
  {.importc: "drmp3_read_pcm_frames_f32", header: DrMp3Header, cdecl.}
proc drmp3SeekToPcmFrame(decoder: ptr DrMp3, frameIndex: uint64): cint
  {.importc: "drmp3_seek_to_pcm_frame", header: DrMp3Header, cdecl.}
proc drmp3GetPcmFrameCount(decoder: ptr DrMp3): uint64
  {.importc: "drmp3_get_pcm_frame_count", header: DrMp3Header, cdecl.}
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

  ## Scratch for one-shot clip decoding (game thread only).
  clipNative: array[MusicChunkFrames * AudioChannels, float32]
  clipPcm: array[(MusicChunkFrames + 2) * AudioChannels, float32]

proc decoderPtr(): ptr DrMp3 =
  cast[ptr DrMp3](addr decoderStore[0])

## Minimal MP3 frame-header scan: skips ID3v2 and reads the first valid frame.
## This is only used to learn the source rate/channel count; dr_mp3 does the
## actual decoding and stream bookkeeping.
proc mp3InfoBytes(data: ptr UncheckedArray[uint8], size: int,
                  rate, channels: var int): bool =
  if data.isNil or size < 4:
    return false

  var offset = 0
  if size >= 10 and data[0] == uint8('I') and data[1] == uint8('D') and
     data[2] == uint8('3'):
    let tagSize = (int(data[6] and 0x7f) shl 21) or
                  (int(data[7] and 0x7f) shl 14) or
                  (int(data[8] and 0x7f) shl 7) or
                  int(data[9] and 0x7f)
    offset = 10 + tagSize
    if (data[5] and 0x10) != 0:      # ID3v2 footer
      offset += 10

  var i = offset
  while i + 4 <= size:
    let b1 = data[i + 1]
    if data[i] != 0xff or (b1 and 0xe0) != 0xe0:
      inc i
      continue
    let version = (b1 shr 3) and 3     # 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5
    let layer = (b1 shr 1) and 3       # 1 = Layer III
    let b2 = data[i + 2]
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
    channels = if ((data[i + 3] shr 6) and 3) == 3: 1 else: 2
    return true
  false

proc mp3InfoFile(path: string, rate, channels: var int): bool =
  var head = newString(64 * 1024)
  var file: File
  if not open(file, path, fmRead):
    return false
  let got = readBuffer(file, addr head[0], head.len)
  close(file)
  if got < 4:
    return false
  mp3InfoBytes(cast[ptr UncheckedArray[uint8]](addr head[0]), got, rate,
               channels)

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
  if not mp3InfoFile(path, sourceRate, sourceChannels):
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

## Decodes a whole MP3 in memory into a mixer-format clip. Used by the clip
## API; the input buffer only has to stay valid for the duration of the call.
proc mp3DecodeMemory*(data: pointer, size: int, clip: var AudioClip): bool =
  clip.samples = nil
  clip.frames = 0
  if data.isNil or size <= 0:
    return false

  var rate = AudioRate
  var channels = AudioChannels
  discard mp3InfoBytes(cast[ptr UncheckedArray[uint8]](data), size, rate,
                       channels)
  if rate <= 0:
    rate = AudioRate

  let store = alloc0(DrMp3StoreBytes)
  if store.isNil:
    return false
  let dec = cast[ptr DrMp3](store)
  if drmp3InitMemory(dec, data, csize_t(size), nil) == 0:
    dealloc(store)
    return false

  let sourceFrames = drmp3GetPcmFrameCount(dec)
  if sourceFrames == 0:
    drmp3Uninit(dec)
    dealloc(store)
    return false

  let ratio = float64(rate) / float64(AudioRate)
  var outFrames = (sourceFrames * uint64(AudioRate) + uint64(rate) - 1) div
                  uint64(rate)
  if outFrames > uint64(high(uint32)):
    outFrames = uint64(high(uint32))
  let output = cast[ptr UncheckedArray[float32]](
    alloc0(int(outFrames) * AudioChannels * sizeof(float32)))
  if output.isNil:
    drmp3Uninit(dec)
    dealloc(store)
    return false

  var remaining = sourceFrames
  var pos = 0.0
  var carryValid = false
  var carryL, carryR: float32
  var written = 0'u64

  while remaining > 0 and written < outFrames:
    let want = min(uint64(MusicChunkFrames), remaining)
    let got = int(drmp3ReadPcmFramesF32(dec, want, addr clipNative[0]))
    if got <= 0:
      break
    remaining -= uint64(got)

    var total: int
    if carryValid:
      clipPcm[0] = carryL
      clipPcm[1] = carryR
      for frame in 0 ..< got:
        let dst = (frame + 1) * AudioChannels
        if channels <= 1:
          let sample = clipNative[frame]
          clipPcm[dst] = sample
          clipPcm[dst + 1] = sample
        else:
          clipPcm[dst] = clipNative[frame * 2]
          clipPcm[dst + 1] = clipNative[frame * 2 + 1]
      total = got + 1
    else:
      for frame in 0 ..< got:
        let dst = frame * AudioChannels
        if channels <= 1:
          let sample = clipNative[frame]
          clipPcm[dst] = sample
          clipPcm[dst + 1] = sample
        else:
          clipPcm[dst] = clipNative[frame * 2]
          clipPcm[dst + 1] = clipNative[frame * 2 + 1]
      total = got

    while pos + 1.0 < float64(total) and written < outFrames:
      let index = int(pos)
      let fraction = float32(pos - float64(index))
      let l0 = clipPcm[index * AudioChannels]
      let r0 = clipPcm[index * AudioChannels + 1]
      let l1 = clipPcm[(index + 1) * AudioChannels]
      let r1 = clipPcm[(index + 1) * AudioChannels + 1]
      output[int(written) * AudioChannels] = l0 + (l1 - l0) * fraction
      output[int(written) * AudioChannels + 1] = r0 + (r1 - r0) * fraction
      inc written
      pos += ratio

    carryL = clipPcm[(total - 1) * AudioChannels]
    carryR = clipPcm[(total - 1) * AudioChannels + 1]
    carryValid = true
    pos -= float64(total - 1)

  drmp3Uninit(dec)
  dealloc(store)

  if written == 0:
    dealloc(output)
    return false
  clip.samples = output
  clip.frames = uint32(written)
  true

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
