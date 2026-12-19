## DirectSound device backend (Windows), loaded from dsound.dll.
##
## We create one looping secondary buffer and a thread that keeps the region
## ahead of the play cursor filled. COM vtable slots are addressed by index so
## the code does not need the SDK headers for the interface layouts.

when defined(windows):
  import std/atomics
  import ../audio_mixer
  import ../audio_thread

  type
    Guid = object
      data1: uint32
      data2: uint16
      data3: uint16
      data4: array[8, uint8]
    WaveFormatEx = object
      formatTag: uint16
      channels: uint16
      samplesPerSec: uint32
      avgBytesPerSec: uint32
      blockAlign: uint16
      bitsPerSample: uint16
      cbSize: uint16
    DsBufferDesc = object
      size: uint32
      flags: uint32
      bufferBytes: uint32
      reserved: uint32
      wfxFormat: ptr WaveFormatEx
      algorithm: Guid

  const
    DsSclNormal = 1'u32
    DsBcapsGlobalFocus = 0x00008000'u32
    DsBcapsGetCurrentPosition2 = 0x00010000'u32
    DsBplayLooping = 1'u32
    BufferBytes = AudioRate * AudioChannels * sizeof(int16)   # one second
    ChunkBytes = RenderChunkFrames * AudioChannels * sizeof(int16)

    # COM vtable indices (IUnknown is 0..2).
    IUnknownRelease = 2
    IDirectSoundCreateBuffer = 3
    IDirectSoundSetCooperativeLevel = 6
    IDirectSoundBufferGetCurrentPosition = 4
    IDirectSoundBufferLock = 11
    IDirectSoundBufferPlay = 12
    IDirectSoundBufferSetCurrentPosition = 13
    IDirectSoundBufferUnlock = 19

  proc directSoundCreate8(guid: ptr Guid, dsound: ptr pointer,
                          outer: pointer): int32
    {.importc: "DirectSoundCreate8", header: "<dsound.h>", stdcall,
      dynlib: "dsound".}
  proc getDesktopWindow(): pointer
    {.importc: "GetDesktopWindow", header: "<windows.h>", stdcall,
      dynlib: "user32".}
  proc sleep(milliseconds: uint32)
    {.importc: "Sleep", header: "<windows.h>", stdcall, dynlib: "kernel32".}

  var
    dsObject: pointer
    dsBuffer: pointer
    dsStop: Atomic[int32]
    dsThread: AudioThread
    dsFillPos: uint32

  proc slot(instance: pointer, index: int): pointer =
    let obj = cast[ptr UncheckedArray[pointer]](instance)
    let vtbl = cast[ptr UncheckedArray[pointer]](obj[0])
    vtbl[index]

  proc release(instance: var pointer): uint32 =
    if instance.isNil:
      return 0
    let fn = cast[proc (this: pointer): uint32 {.stdcall.}](slot(instance,
      IUnknownRelease))
    result = fn(instance)
    instance = nil

  proc fillChunk() =
    var p1, p2: pointer
    var b1, b2: uint32
    let lockFn = cast[proc (this: pointer, offset: uint32, bytes: uint32,
      p1: ptr pointer, b1: ptr uint32, p2: ptr pointer, b2: ptr uint32,
      flags: uint32): int32 {.stdcall.}](
        slot(dsBuffer, IDirectSoundBufferLock))
    if lockFn(dsBuffer, dsFillPos, uint32(ChunkBytes), addr p1, addr b1,
              addr p2, addr b2, 0) != 0:
      return

    var samples: array[RenderChunkFrames * AudioChannels, int16]
    mixerRenderS16(cast[ptr UncheckedArray[int16]](addr samples[0]),
                   uint32(RenderChunkFrames))
    let bytes = cast[ptr UncheckedArray[uint8]](addr samples[0])
    if not p1.isNil:
      copyMem(p1, addr bytes[0], int(b1))
    if not p2.isNil and b2 > 0:
      copyMem(p2, addr bytes[int(b1)], int(b2))

    let unlockFn = cast[proc (this: pointer, p1: pointer, b1: uint32,
      p2: pointer, b2: uint32): int32 {.stdcall.}](
        slot(dsBuffer, IDirectSoundBufferUnlock))
    discard unlockFn(dsBuffer, p1, b1, p2, b2)
    dsFillPos = (dsFillPos + uint32(ChunkBytes)) mod uint32(BufferBytes)

  proc renderLoop(arg: pointer): uint32 {.stdcall.} =
    while dsStop.load() == 0:
      var playPos, writePos: uint32
      let posFn = cast[proc (this: pointer, play: ptr uint32,
        write: ptr uint32): int32 {.stdcall.}](
          slot(dsBuffer, IDirectSoundBufferGetCurrentPosition))
      if posFn(dsBuffer, addr playPos, addr writePos) != 0:
        break
      let ahead = (dsFillPos - playPos + uint32(BufferBytes)) mod
                  uint32(BufferBytes)
      if ahead < uint32(BufferBytes div 2):
        fillChunk()
      sleep(5)
    0'u32

  proc directsoundOpen*(): bool =
    if not dsObject.isNil:
      return true
    if directSoundCreate8(nil, addr dsObject, nil) != 0:
      dsObject = nil
      return false

    let setLevel = cast[proc (this: pointer, hwnd: pointer,
      level: uint32): int32 {.stdcall.}](
        slot(dsObject, IDirectSoundSetCooperativeLevel))
    if setLevel(dsObject, getDesktopWindow(), DsSclNormal) != 0:
      discard release(dsObject)
      return false

    var format = WaveFormatEx(formatTag: 1, channels: uint16(AudioChannels),
      samplesPerSec: uint32(AudioRate),
      avgBytesPerSec: uint32(AudioRate * AudioChannels * sizeof(int16)),
      blockAlign: uint16(AudioChannels * sizeof(int16)),
      bitsPerSample: uint16(sizeof(int16) * 8), cbSize: 0)
    var desc = DsBufferDesc(
      size: uint32(sizeof(DsBufferDesc)),
      flags: DsBcapsGlobalFocus or DsBcapsGetCurrentPosition2,
      bufferBytes: uint32(BufferBytes), reserved: 0,
      wfxFormat: addr format)
    let createFn = cast[proc (this: pointer, desc: ptr DsBufferDesc,
      buffer: ptr pointer, outer: pointer): int32 {.stdcall.}](
        slot(dsObject, IDirectSoundCreateBuffer))
    if createFn(dsObject, addr desc, addr dsBuffer, nil) != 0 or
       dsBuffer.isNil:
      dsBuffer = nil
      discard release(dsObject)
      return false

    let setPosFn = cast[proc (this: pointer, pos: uint32): int32 {.stdcall.}](
      slot(dsBuffer, IDirectSoundBufferSetCurrentPosition))
    discard setPosFn(dsBuffer, 0)
    dsFillPos = 0
    for i in 0 ..< (BufferBytes div ChunkBytes) div 2:
      fillChunk()

    let playFn = cast[proc (this: pointer, reserved1: uint32,
      priority: uint32, flags: uint32): int32 {.stdcall.}](
        slot(dsBuffer, IDirectSoundBufferPlay))
    if playFn(dsBuffer, 0, 0, DsBplayLooping) != 0:
      discard release(dsBuffer)
      discard release(dsObject)
      return false

    dsStop.store(0)
    if not threadStart(dsThread, renderLoop, nil):
      discard release(dsBuffer)
      discard release(dsObject)
      return false
    stderr.writeLine("[ba-audio] DirectSound device ready: 48000 Hz, 2 ch, s16")
    true

  proc directsoundClose*() =
    if dsObject.isNil:
      return
    dsStop.store(1)
    threadJoin(dsThread)
    discard release(dsBuffer)
    discard release(dsObject)

else:
  proc directsoundOpen*(): bool = false
  proc directsoundClose*() = discard
