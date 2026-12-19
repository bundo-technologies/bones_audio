## JACK device backend (Linux), loaded with dlopen. JACK calls our process
## callback on its own realtime thread, so this backend does not spawn one.
## The server must run at 48 kHz: the mixer format is fixed and JACK cannot be
## resampled from the callback without allocating, so a different rate is
## rejected and the probe moves on to OSS.

when defined(linux):
  import std/dynlib
  import ../audio_mixer

  type
    JackProcess = proc (nframes: uint32, arg: pointer): cint {.cdecl.}
    JackClientOpen = proc (clientName: cstring, options: cint,
                           status: ptr cint): pointer {.cdecl.}
    JackPortRegister = proc (client: pointer, portName: cstring,
                             portType: cstring, flags: culong,
                             bufferSize: culong): pointer {.cdecl.}
    JackSetProcessCallback = proc (client: pointer, process: JackProcess,
                                   arg: pointer): cint {.cdecl.}
    JackActivate = proc (client: pointer): cint {.cdecl.}
    JackDeactivate = proc (client: pointer): cint {.cdecl.}
    JackClientClose = proc (client: pointer): cint {.cdecl.}
    JackPortGetBuffer = proc (port: pointer, nframes: uint32): pointer
      {.cdecl.}
    JackGetSampleRate = proc (client: pointer): uint32 {.cdecl.}

  const
    PortIsOutput = 0x200'u32
    DefaultAudioType = "32 bit float mono audio"

  var
    jackLib: LibHandle
    jackClient: pointer
    jackLeft: pointer
    jackRight: pointer
    jackOpenFn: JackClientOpen
    jackRegisterFn: JackPortRegister
    jackSetProcessFn: JackSetProcessCallback
    jackActivateFn: JackActivate
    jackDeactivateFn: JackDeactivate
    jackCloseFn: JackClientClose
    jackGetBufferFn: JackPortGetBuffer
    jackGetRateFn: JackGetSampleRate
    jackMix: array[RenderChunkFrames * AudioChannels, float32]

  proc processCallback(nframes: uint32, arg: pointer): cint {.cdecl.} =
    let left = cast[ptr UncheckedArray[float32]](
      jackGetBufferFn(jackLeft, nframes))
    let right = cast[ptr UncheckedArray[float32]](
      jackGetBufferFn(jackRight, nframes))
    var done = 0'u32
    while done < nframes:
      let count = min(nframes - done, uint32(RenderChunkFrames))
      mixerRender(cast[ptr UncheckedArray[float32]](addr jackMix[0]), count)
      for i in 0 ..< int(count):
        left[int(done) + i] = jackMix[i * AudioChannels]
        right[int(done) + i] = jackMix[i * AudioChannels + 1]
      done += count
    0

  proc jackOpen*(): bool =
    if not jackClient.isNil:
      return true
    jackLib = loadLib("libjack.so.0")
    if jackLib.isNil:
      return false
    jackOpenFn = cast[JackClientOpen](symAddr(jackLib, "jack_client_open"))
    jackRegisterFn = cast[JackPortRegister](
      symAddr(jackLib, "jack_port_register"))
    jackSetProcessFn = cast[JackSetProcessCallback](
      symAddr(jackLib, "jack_set_process_callback"))
    jackActivateFn = cast[JackActivate](symAddr(jackLib, "jack_activate"))
    jackDeactivateFn = cast[JackDeactivate](
      symAddr(jackLib, "jack_deactivate"))
    jackCloseFn = cast[JackClientClose](
      symAddr(jackLib, "jack_client_close"))
    jackGetBufferFn = cast[JackPortGetBuffer](
      symAddr(jackLib, "jack_port_get_buffer"))
    jackGetRateFn = cast[JackGetSampleRate](
      symAddr(jackLib, "jack_get_sample_rate"))
    if jackOpenFn.isNil or jackRegisterFn.isNil or
       jackSetProcessFn.isNil or jackActivateFn.isNil or
       jackDeactivateFn.isNil or jackCloseFn.isNil or
       jackGetBufferFn.isNil or jackGetRateFn.isNil:
      unloadLib(jackLib)
      jackLib = nil
      return false

    var status: cint
    jackClient = jackOpenFn("bones_audio", 0, addr status)
    if jackClient.isNil:
      unloadLib(jackLib)
      jackLib = nil
      return false
    if jackGetRateFn(jackClient) != uint32(AudioRate):
      stderr.writeLine("[ba-audio] JACK server rate is not 48000, skipping")
      discard jackCloseFn(jackClient)
      jackClient = nil
      unloadLib(jackLib)
      jackLib = nil
      return false

    jackLeft = jackRegisterFn(jackClient, "out_l", DefaultAudioType,
                              culong(PortIsOutput), 0)
    jackRight = jackRegisterFn(jackClient, "out_r", DefaultAudioType,
                               culong(PortIsOutput), 0)
    if jackLeft.isNil or jackRight.isNil or
       jackSetProcessFn(jackClient, processCallback, nil) != 0 or
       jackActivateFn(jackClient) != 0:
      discard jackCloseFn(jackClient)
      jackClient = nil
      unloadLib(jackLib)
      jackLib = nil
      return false
    stderr.writeLine("[ba-audio] JACK device ready: 48000 Hz, 2 ch, f32")
    true

  proc jackClose*() =
    if jackClient.isNil:
      return
    discard jackDeactivateFn(jackClient)
    discard jackCloseFn(jackClient)
    jackClient = nil
    unloadLib(jackLib)
    jackLib = nil

else:
  proc jackOpen*(): bool = false
  proc jackClose*() = discard
