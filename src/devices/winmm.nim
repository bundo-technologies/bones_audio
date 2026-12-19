## WinMM device backend (Windows), loaded dynamically from winmm.dll.
##
## waveOut is the most portable Windows sink: we keep a few prepared WAVEHDR
## buffers, render s16 chunks into whichever buffer the driver has finished
## with, and requeue it. No callback runs inside the mixer.

when defined(windows):
  import std/atomics
  import ../audio_mixer
  import ../audio_thread

  type
    WaveFormatEx = object
      formatTag: uint16
      channels: uint16
      samplesPerSec: uint32
      avgBytesPerSec: uint32
      blockAlign: uint16
      bitsPerSample: uint16
      cbSize: uint16
    WaveHdr = object
      data: pointer
      bufferLength: uint32
      bytesRecorded: uint32
      user: uint
      flags: uint32
      loops: uint32
      next: ptr WaveHdr
      reserved: uint

  const
    WaveMapper = 0xFFFFFFFF'u32
    FormatPcm = 1'u16
    CallbackNull = 0'u32
    HdrDone = 1'u32
    BufferCount = 4

  proc waveOutGetNumDevs(): uint32
    {.importc: "waveOutGetNumDevs", header: "<mmsystem.h>", stdcall,
      dynlib: "winmm".}
  proc waveOutOpen(handle: ptr pointer, device: uint32,
                   format: ptr WaveFormatEx, callback: uint,
                   instance: uint, flags: uint32): uint32
    {.importc: "waveOutOpen", header: "<mmsystem.h>", stdcall,
      dynlib: "winmm".}
  proc waveOutPrepareHeader(handle: pointer, header: ptr WaveHdr,
                            size: uint32): uint32
    {.importc: "waveOutPrepareHeader", header: "<mmsystem.h>", stdcall,
      dynlib: "winmm".}
  proc waveOutUnprepareHeader(handle: pointer, header: ptr WaveHdr,
                              size: uint32): uint32
    {.importc: "waveOutUnprepareHeader", header: "<mmsystem.h>", stdcall,
      dynlib: "winmm".}
  proc waveOutWrite(handle: pointer, header: ptr WaveHdr,
                    size: uint32): uint32
    {.importc: "waveOutWrite", header: "<mmsystem.h>", stdcall,
      dynlib: "winmm".}
  proc waveOutReset(handle: pointer): uint32
    {.importc: "waveOutReset", header: "<mmsystem.h>", stdcall,
      dynlib: "winmm".}
  proc waveOutClose(handle: pointer): uint32
    {.importc: "waveOutClose", header: "<mmsystem.h>", stdcall,
      dynlib: "winmm".}
  proc sleep(milliseconds: uint32)
    {.importc: "Sleep", header: "<windows.h>", stdcall, dynlib: "kernel32".}

  var
    winmmHandle: pointer
    winmmStop: Atomic[int32]
    winmmThread: AudioThread
    winmmHeaders: array[BufferCount, WaveHdr]
    winmmBuffers: array[BufferCount, array[RenderChunkFrames * AudioChannels,
                                            int16]]

  proc renderInto(index: int) =
    mixerRenderS16(
      cast[ptr UncheckedArray[int16]](addr winmmBuffers[index][0]),
      uint32(RenderChunkFrames))
    winmmHeaders[index].flags = winmmHeaders[index].flags and not HdrDone
    discard waveOutWrite(winmmHandle, addr winmmHeaders[index],
                         uint32(sizeof(WaveHdr)))

  proc renderLoop(arg: pointer): uint32 {.stdcall.} =
    while winmmStop.load() == 0:
      for i in 0 ..< BufferCount:
        if (winmmHeaders[i].flags and HdrDone) != 0:
          renderInto(i)
      sleep(5)
    0'u32

  proc winmmOpen*(): bool =
    if not winmmHandle.isNil:
      return true
    if waveOutGetNumDevs() == 0:
      return false
    var format = WaveFormatEx(formatTag: FormatPcm,
                              channels: uint16(AudioChannels),
                              samplesPerSec: uint32(AudioRate),
                              avgBytesPerSec: uint32(AudioRate *
                                AudioChannels * sizeof(int16)),
                              blockAlign: uint16(AudioChannels *
                                sizeof(int16)),
                              bitsPerSample: uint16(sizeof(int16) * 8),
                              cbSize: 0)
    if waveOutOpen(addr winmmHandle, WaveMapper, addr format, 0, 0,
                   CallbackNull) != 0:
      winmmHandle = nil
      return false

    for i in 0 ..< BufferCount:
      winmmHeaders[i] = WaveHdr(
        data: addr winmmBuffers[i][0],
        bufferLength: uint32(RenderChunkFrames * AudioChannels *
                            sizeof(int16)))
      if waveOutPrepareHeader(winmmHandle, addr winmmHeaders[i],
                              uint32(sizeof(WaveHdr))) != 0:
        discard waveOutClose(winmmHandle)
        winmmHandle = nil
        return false
      renderInto(i)

    winmmStop.store(0)
    if not threadStart(winmmThread, renderLoop, nil):
      discard waveOutClose(winmmHandle)
      winmmHandle = nil
      return false
    stderr.writeLine("[ba-audio] WinMM device ready: 48000 Hz, 2 ch, s16")
    true

  proc winmmClose*() =
    if winmmHandle.isNil:
      return
    winmmStop.store(1)
    threadJoin(winmmThread)
    discard waveOutReset(winmmHandle)
    for i in 0 ..< BufferCount:
      discard waveOutUnprepareHeader(winmmHandle, addr winmmHeaders[i],
                                     uint32(sizeof(WaveHdr)))
    discard waveOutClose(winmmHandle)
    winmmHandle = nil

else:
  proc winmmOpen*(): bool = false
  proc winmmClose*() = discard
