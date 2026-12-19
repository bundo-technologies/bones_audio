## OSS device backend (Linux), no library to load: it opens /dev/dsp and
## negotiates s16 stereo at 48 kHz with the classic OSS ioctls. Last in the
## probe order because modern systems usually have no /dev/dsp.

when defined(linux):
  import std/atomics
  import ../audio_mixer
  import ../audio_thread

  const
    WriteOnly = 1
    DspPath = "/dev/dsp"
    DspSync = culong(0x5001)
    DspSpeed = culong(0xC0045002)
    DspChannels = culong(0xC0045006)
    DspSetFmt = culong(0xC0045005)
    FmtS16 =
      when cpuEndian == littleEndian: cint(0x10)
      else: cint(0x20)

  proc cOpen(path: cstring, flags: cint): cint
    {.importc: "open", header: "<fcntl.h>", varargs.}
  proc cIoctl(fd: cint, request: culong, arg: pointer): cint
    {.importc: "ioctl", header: "<sys/ioctl.h>", varargs.}
  proc cWrite(fd: cint, buffer: pointer, count: csize_t): int
    {.importc: "write", header: "<unistd.h>".}
  proc cClose(fd: cint): cint
    {.importc: "close", header: "<unistd.h>".}

  var
    ossFd: cint = -1
    ossStop: Atomic[int32]
    ossThread: AudioThread
    ossBuffer: array[RenderChunkFrames * AudioChannels, int16]

  proc renderLoop(arg: pointer): pointer {.cdecl.} =
    while ossStop.load() == 0:
      mixerRenderS16(cast[ptr UncheckedArray[int16]](addr ossBuffer[0]),
                     uint32(RenderChunkFrames))
      var written = 0
      let bytes = RenderChunkFrames * AudioChannels * sizeof(int16)
      while written < bytes:
        let n = cWrite(ossFd, addr ossBuffer[written div sizeof(int16)], 
                       csize_t(bytes - written))
        if n <= 0:
          return nil
        written += n
    nil

  proc ossOpen*(): bool =
    if ossFd >= 0:
      return true
    ossFd = cOpen(DspPath, WriteOnly)
    if ossFd < 0:
      return false

    var value: cint = cint(AudioRate)
    if cIoctl(ossFd, DspSpeed, addr value) < 0:
      discard cClose(ossFd)
      ossFd = -1
      return false
    value = cint(AudioChannels)
    if cIoctl(ossFd, DspChannels, addr value) < 0:
      discard cClose(ossFd)
      ossFd = -1
      return false
    value = FmtS16
    if cIoctl(ossFd, DspSetFmt, addr value) < 0:
      discard cClose(ossFd)
      ossFd = -1
      return false
    discard cIoctl(ossFd, DspSync, nil)

    ossStop.store(0)
    if not threadStart(ossThread, renderLoop, nil):
      discard cClose(ossFd)
      ossFd = -1
      return false
    stderr.writeLine("[ba-audio] OSS device ready: 48000 Hz, 2 ch, s16")
    true

  proc ossClose*() =
    if ossFd < 0:
      return
    ossStop.store(1)
    threadJoin(ossThread)
    discard cClose(ossFd)
    ossFd = -1

else:
  proc ossOpen*(): bool = false
  proc ossClose*() = discard
