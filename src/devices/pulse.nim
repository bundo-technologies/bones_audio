## PulseAudio device backend (Linux), loaded with dlopen through the
## synchronous pa_simple API. We render on our own thread and hand ALSA-style
## s16 chunks to the Pulse server.

when defined(linux):
  import std/[dynlib, atomics]
  import ../audio_mixer
  import ../audio_thread

  type
    PaSampleSpec = object
      format: cint
      rate: uint32
      channels: uint8
    PaSimple = pointer
    PaSimpleNew = proc (server, name: cstring, direction: cint,
                        device, streamName: cstring,
                        spec: ptr PaSampleSpec, map, attr: pointer,
                        error: ptr cint): PaSimple {.cdecl.}
    PaSimpleWrite = proc (stream: PaSimple, data: pointer, bytes: csize_t,
                          error: ptr cint): cint {.cdecl.}
    PaSimpleDrain = proc (stream: PaSimple, error: ptr cint): cint {.cdecl.}
    PaSimpleFree = proc (stream: PaSimple) {.cdecl.}

  const
    StreamPlayback = 1
    SampleS16Le = 3

  var
    pulseLib: LibHandle
    pulseSimpleLib: LibHandle
    pulseStream: PaSimple
    pulseStop: Atomic[int32]
    pulseThread: AudioThread
    pulseNewFn: PaSimpleNew
    pulseWriteFn: PaSimpleWrite
    pulseDrainFn: PaSimpleDrain
    pulseFreeFn: PaSimpleFree
    pulseBuffer: array[RenderChunkFrames * AudioChannels, int16]

  proc renderLoop(arg: pointer): pointer {.cdecl.} =
    let bytes = csize_t(RenderChunkFrames * AudioChannels * sizeof(int16))
    while pulseStop.load() == 0:
      mixerRenderS16(cast[ptr UncheckedArray[int16]](addr pulseBuffer[0]),
                     uint32(RenderChunkFrames))
      var error: cint
      if pulseWriteFn(pulseStream, addr pulseBuffer[0], bytes, addr error) < 0:
        break
    nil

  proc pulseOpen*(): bool =
    if not pulseStream.isNil:
      return true
    pulseSimpleLib = loadLib("libpulse-simple.so.0")
    if pulseSimpleLib.isNil:
      return false
    pulseLib = loadLib("libpulse.so.0")
    pulseNewFn = cast[PaSimpleNew](symAddr(pulseSimpleLib, "pa_simple_new"))
    pulseWriteFn = cast[PaSimpleWrite](
      symAddr(pulseSimpleLib, "pa_simple_write"))
    pulseDrainFn = cast[PaSimpleDrain](
      symAddr(pulseSimpleLib, "pa_simple_drain"))
    pulseFreeFn = cast[PaSimpleFree](
      symAddr(pulseSimpleLib, "pa_simple_free"))
    if pulseNewFn.isNil or pulseWriteFn.isNil or pulseDrainFn.isNil or
       pulseFreeFn.isNil:
      unloadLib(pulseSimpleLib)
      if not pulseLib.isNil:
        unloadLib(pulseLib)
      pulseSimpleLib = nil
      pulseLib = nil
      return false

    var spec = PaSampleSpec(format: SampleS16Le, rate: uint32(AudioRate),
                            channels: uint8(AudioChannels))
    var error: cint
    pulseStream = pulseNewFn(nil, "bones_audio", StreamPlayback, nil,
                             "game audio", addr spec, nil, nil, addr error)
    if pulseStream.isNil:
      unloadLib(pulseSimpleLib)
      if not pulseLib.isNil:
        unloadLib(pulseLib)
      pulseSimpleLib = nil
      pulseLib = nil
      return false

    pulseStop.store(0)
    if not threadStart(pulseThread, renderLoop, nil):
      pulseFreeFn(pulseStream)
      pulseStream = nil
      unloadLib(pulseSimpleLib)
      if not pulseLib.isNil:
        unloadLib(pulseLib)
      pulseSimpleLib = nil
      pulseLib = nil
      return false
    stderr.writeLine("[ba-audio] PulseAudio device ready: 48000 Hz, 2 ch, s16")
    true

  proc pulseClose*() =
    if pulseStream.isNil:
      return
    pulseStop.store(1)
    threadJoin(pulseThread)
    var error: cint
    discard pulseDrainFn(pulseStream, addr error)
    pulseFreeFn(pulseStream)
    pulseStream = nil
    unloadLib(pulseSimpleLib)
    pulseSimpleLib = nil
    if not pulseLib.isNil:
      unloadLib(pulseLib)
      pulseLib = nil

else:
  proc pulseOpen*(): bool = false
  proc pulseClose*() = discard
