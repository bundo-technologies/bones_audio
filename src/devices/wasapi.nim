## WASAPI device backend (Windows), shared mode through the COM interfaces.
##
## COM objects are addressed by vtable index so the interface layouts do not
## need the SDK headers. The mixer is fixed at 48 kHz stereo f32; the WASAPI
## shared-mode mix format must match that (it normally does), otherwise the
## probe fails and DirectSound/WinMM get a turn.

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

  const
    ClsCtxAll = 23'u32
    CoInitApartmentThreaded = 2'u32
    ShareModeShared = 0'i32
    RenderEndpoint = 0'i32
    ConsoleRole = 0'i32
    HnsBuffer100Ms = 1_000_000'i64

    ClsidMMDeviceEnumerator = Guid(
      data1: 0xBCDE0395'u32, data2: 0xE52F'u16, data3: 0x467C'u16,
      data4: [0x8E'u8, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E])
    IidIMMDeviceEnumerator = Guid(
      data1: 0xA95664D2'u32, data2: 0x9614'u16, data3: 0x4F35'u16,
      data4: [0xA7'u8, 0x46, 0xDE, 0x8D, 0xB6, 0x36, 0x17, 0xE6])
    IidIAudioClient = Guid(
      data1: 0x1CB9AD4C'u32, data2: 0xDBFA'u16, data3: 0x4C32'u16,
      data4: [0xB1'u8, 0x78, 0xC2, 0xF5, 0x68, 0xA7, 0x03, 0xB2])
    IidIAudioRenderClient = Guid(
      data1: 0xF294ACFC'u32, data2: 0x3146'u16, data3: 0x4483'u16,
      data4: [0xA7'u8, 0xBF, 0xAD, 0xDC, 0xA7, 0xC2, 0x60, 0xE2])

    # COM vtable indices (IUnknown is 0..2).
    IUnknownRelease = 2
    IMMDeviceActivate = 3
    IMMDeviceEnumeratorGetDefaultEndpoint = 4
    IAudioClientInitialize = 3
    IAudioClientGetBufferSize = 4
    IAudioClientGetCurrentPadding = 6
    IAudioClientGetMixFormat = 8
    IAudioClientStart = 10
    IAudioClientStop = 11
    IAudioClientGetService = 14
    IAudioRenderClientGetBuffer = 3
    IAudioRenderClientReleaseBuffer = 4

  proc coInitializeEx(reserved: pointer, flags: uint32): int32
    {.importc: "CoInitializeEx", header: "<objbase.h>", stdcall,
      dynlib: "ole32".}
  proc coUninitialize()
    {.importc: "CoUninitialize", header: "<objbase.h>", stdcall,
      dynlib: "ole32".}
  proc coCreateInstance(clsid: ptr Guid, outer: pointer, context: uint32,
                        iid: ptr Guid, instance: ptr pointer): int32
    {.importc: "CoCreateInstance", header: "<objbase.h>", stdcall,
      dynlib: "ole32".}
  proc sleep(milliseconds: uint32)
    {.importc: "Sleep", header: "<windows.h>", stdcall, dynlib: "kernel32".}

  var
    wasapiEnumerator: pointer
    wasapiDevice: pointer
    wasapiClient: pointer
    wasapiRender: pointer
    wasapiBufferFrames: uint32
    wasapiStop: Atomic[int32]
    wasapiThread: AudioThread
    wasapiComInitialized: bool

  proc slot(instance: pointer, index: int): pointer =
    let obj = cast[ptr UncheckedArray[pointer]](instance)
    let vtbl = cast[ptr UncheckedArray[pointer]](obj[0])
    vtbl[index]

  proc release(instance: var pointer) =
    if instance.isNil:
      return
    let fn = cast[proc (this: pointer): uint32 {.stdcall.}](
      slot(instance, IUnknownRelease))
    discard fn(instance)
    instance = nil

  proc renderLoop(arg: pointer): uint32 {.stdcall.} =
    while wasapiStop.load() == 0:
      var padding: uint32
      let paddingFn = cast[proc (this: pointer, padding: ptr uint32): int32
        {.stdcall.}](slot(wasapiClient, IAudioClientGetCurrentPadding))
      if paddingFn(wasapiClient, addr padding) != 0:
        break
      if padding >= wasapiBufferFrames:
        sleep(5)
        continue
      let available = wasapiBufferFrames - padding
      var data: pointer
      let getFn = cast[proc (this: pointer, frames: uint32,
        data: ptr pointer): int32 {.stdcall.}](
          slot(wasapiRender, IAudioRenderClientGetBuffer))
      if getFn(wasapiRender, available, addr data) != 0:
        break
      mixerRender(cast[ptr UncheckedArray[float32]](data), available)
      let releaseFn = cast[proc (this: pointer, frames: uint32,
        flags: uint32): int32 {.stdcall.}](
          slot(wasapiRender, IAudioRenderClientReleaseBuffer))
      discard releaseFn(wasapiRender, available, 0)
      sleep(5)
    0'u32

  proc wasapiOpen*(): bool =
    if not wasapiClient.isNil:
      return true
    let hr = coInitializeEx(nil, CoInitApartmentThreaded)
    wasapiComInitialized = hr >= 0
    if hr < 0 and hr != 1:
      return false

    if coCreateInstance(addr ClsidMMDeviceEnumerator, nil, ClsCtxAll,
                        addr IidIMMDeviceEnumerator,
                        addr wasapiEnumerator) < 0 or
       wasapiEnumerator.isNil:
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false

    let getEndpointFn = cast[proc (this: pointer, flow: int32, role: int32,
      endpoint: ptr pointer): int32 {.stdcall.}](
        slot(wasapiEnumerator, IMMDeviceEnumeratorGetDefaultEndpoint))
    if getEndpointFn(wasapiEnumerator, RenderEndpoint, ConsoleRole,
                     addr wasapiDevice) < 0 or wasapiDevice.isNil:
      release(wasapiEnumerator)
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false

    let activateFn = cast[proc (this: pointer, iid: ptr Guid,
      context: uint32, params: pointer, instance: ptr pointer): int32
      {.stdcall.}](slot(wasapiDevice, IMMDeviceActivate))
    if activateFn(wasapiDevice, addr IidIAudioClient, ClsCtxAll, nil,
                  addr wasapiClient) < 0 or wasapiClient.isNil:
      release(wasapiDevice)
      release(wasapiEnumerator)
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false

    var format: ptr WaveFormatEx
    let mixFormatFn = cast[proc (this: pointer,
      format: ptr ptr WaveFormatEx): int32 {.stdcall.}](
        slot(wasapiClient, IAudioClientGetMixFormat))
    if mixFormatFn(wasapiClient, addr format) < 0 or format.isNil:
      release(wasapiClient)
      release(wasapiDevice)
      release(wasapiEnumerator)
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false

    if format.channels != uint16(AudioChannels) or
       format.samplesPerSec != uint32(AudioRate) or
       format.bitsPerSample != 32:
      stderr.writeLine("[ba-audio] WASAPI mix format is not 48 kHz stereo f32")
      release(wasapiClient)
      release(wasapiDevice)
      release(wasapiEnumerator)
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false

    let initializeFn = cast[proc (this: pointer, shareMode: int32,
      flags: uint32, duration: int64, periodicity: int64,
      format: ptr WaveFormatEx, session: ptr Guid): int32 {.stdcall.}](
        slot(wasapiClient, IAudioClientInitialize))
    if initializeFn(wasapiClient, ShareModeShared, 0, HnsBuffer100Ms, 0,
                    format, nil) < 0:
      release(wasapiClient)
      release(wasapiDevice)
      release(wasapiEnumerator)
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false

    let getSizeFn = cast[proc (this: pointer, frames: ptr uint32): int32
      {.stdcall.}](slot(wasapiClient, IAudioClientGetBufferSize))
    if getSizeFn(wasapiClient, addr wasapiBufferFrames) < 0:
      release(wasapiClient)
      release(wasapiDevice)
      release(wasapiEnumerator)
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false

    let getServiceFn = cast[proc (this: pointer, iid: ptr Guid,
      service: ptr pointer): int32 {.stdcall.}](
        slot(wasapiClient, IAudioClientGetService))
    if getServiceFn(wasapiClient, addr IidIAudioRenderClient,
                    addr wasapiRender) < 0 or wasapiRender.isNil:
      release(wasapiClient)
      release(wasapiDevice)
      release(wasapiEnumerator)
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false

    # Prime the buffer with silence, then start the clock and the feeder.
    var silence: pointer
    let getFn = cast[proc (this: pointer, frames: uint32,
      data: ptr pointer): int32 {.stdcall.}](
        slot(wasapiRender, IAudioRenderClientGetBuffer))
    if getFn(wasapiRender, wasapiBufferFrames, addr silence) == 0:
      zeroMem(silence, int(wasapiBufferFrames) * AudioChannels *
                       sizeof(float32))
      let releaseFn = cast[proc (this: pointer, frames: uint32,
        flags: uint32): int32 {.stdcall.}](
          slot(wasapiRender, IAudioRenderClientReleaseBuffer))
      discard releaseFn(wasapiRender, wasapiBufferFrames, 0)

    let startFn = cast[proc (this: pointer): int32 {.stdcall.}](
      slot(wasapiClient, IAudioClientStart))
    if startFn(wasapiClient) < 0:
      release(wasapiRender)
      release(wasapiClient)
      release(wasapiDevice)
      release(wasapiEnumerator)
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false

    wasapiStop.store(0)
    if not threadStart(wasapiThread, renderLoop, nil):
      release(wasapiRender)
      release(wasapiClient)
      release(wasapiDevice)
      release(wasapiEnumerator)
      if wasapiComInitialized: coUninitialize()
      wasapiComInitialized = false
      return false
    stderr.writeLine("[ba-audio] WASAPI device ready: 48000 Hz, 2 ch, f32")
    true

  proc wasapiClose*() =
    if wasapiClient.isNil:
      return
    wasapiStop.store(1)
    threadJoin(wasapiThread)
    let stopFn = cast[proc (this: pointer): int32 {.stdcall.}](
      slot(wasapiClient, IAudioClientStop))
    discard stopFn(wasapiClient)
    release(wasapiRender)
    release(wasapiClient)
    release(wasapiDevice)
    release(wasapiEnumerator)
    if wasapiComInitialized:
      coUninitialize()
      wasapiComInitialized = false

else:
  proc wasapiOpen*(): bool = false
  proc wasapiClose*() = discard
