## ALSA device backend (Linux), loaded with dlopen so the build does not need
## libasound headers or a link-time dependency. The library negotiates 48 kHz
## stereo s16 through ALSA's plug layer; the mixer renders in chunks.

when defined(linux):
  import std/[dynlib, atomics]
  import ../audio_mixer
  import ../audio_thread

  type
    SndPcmOpen = proc (pcm: ptr pointer, name: cstring, stream: cint,
                       mode: cint): cint {.cdecl.}
    SndPcmSetParams = proc (pcm: pointer, format: cint, access: cint,
                            channels: cuint, rate: cuint,
                            softResample: cint, latency: cuint): cint
      {.cdecl.}
    SndPcmWritei = proc (pcm: pointer, buffer: pointer,
                         frames: culong): clong {.cdecl.}
    SndPcmRecover = proc (pcm: pointer, err: cint, silent: cint): cint
      {.cdecl.}
    SndPcmDrain = proc (pcm: pointer): cint {.cdecl.}
    SndPcmClose = proc (pcm: pointer): cint {.cdecl.}

  const
    PcmStreamPlayback = 0
    PcmFormatS16Le = 2
    PcmAccessRwInterleaved = 3
    LatencyMicros = 100000'u32

  var
    alsaLib: LibHandle
    alsaPcm: pointer
    alsaStop: Atomic[int32]
    alsaThread: AudioThread
    alsaOpenFn: SndPcmOpen
    alsaSetParamsFn: SndPcmSetParams
    alsaWriteiFn: SndPcmWritei
    alsaRecoverFn: SndPcmRecover
    alsaDrainFn: SndPcmDrain
    alsaCloseFn: SndPcmClose
    alsaBuffer: array[RenderChunkFrames * AudioChannels, int16]

  proc renderLoop(arg: pointer): pointer {.cdecl.} =
    while alsaStop.load() == 0:
      mixerRenderS16(cast[ptr UncheckedArray[int16]](addr alsaBuffer[0]),
                     uint32(RenderChunkFrames))
      var written = 0
      while written < RenderChunkFrames and alsaStop.load() == 0:
        let frames = alsaWriteiFn(alsaPcm,
          addr alsaBuffer[written * AudioChannels],
          culong(RenderChunkFrames - written))
        if frames < 0:
          if alsaRecoverFn(alsaPcm, cint(frames), 1) < 0:
            return nil
        else:
          written += int(frames)
    nil

  proc alsaOpen*(): bool =
    if not alsaPcm.isNil:
      return true
    alsaLib = loadLib("libasound.so.2")
    if alsaLib.isNil:
      return false
    alsaOpenFn = cast[SndPcmOpen](symAddr(alsaLib, "snd_pcm_open"))
    alsaSetParamsFn = cast[SndPcmSetParams](
      symAddr(alsaLib, "snd_pcm_set_params"))
    alsaWriteiFn = cast[SndPcmWritei](symAddr(alsaLib, "snd_pcm_writei"))
    alsaRecoverFn = cast[SndPcmRecover](symAddr(alsaLib, "snd_pcm_recover"))
    alsaDrainFn = cast[SndPcmDrain](symAddr(alsaLib, "snd_pcm_drain"))
    alsaCloseFn = cast[SndPcmClose](symAddr(alsaLib, "snd_pcm_close"))
    if alsaOpenFn.isNil or alsaSetParamsFn.isNil or alsaWriteiFn.isNil or
       alsaRecoverFn.isNil or alsaDrainFn.isNil or alsaCloseFn.isNil:
      unloadLib(alsaLib)
      alsaLib = nil
      return false

    if alsaOpenFn(addr alsaPcm, "default", PcmStreamPlayback, 0) < 0:
      alsaPcm = nil
      unloadLib(alsaLib)
      alsaLib = nil
      return false
    if alsaSetParamsFn(alsaPcm, PcmFormatS16Le, PcmAccessRwInterleaved,
                       cuint(AudioChannels), cuint(AudioRate), 1,
                       LatencyMicros) < 0:
      discard alsaCloseFn(alsaPcm)
      alsaPcm = nil
      unloadLib(alsaLib)
      alsaLib = nil
      return false

    alsaStop.store(0)
    if not threadStart(alsaThread, renderLoop, nil):
      discard alsaCloseFn(alsaPcm)
      alsaPcm = nil
      unloadLib(alsaLib)
      alsaLib = nil
      return false
    stderr.writeLine("[ba-audio] ALSA device ready: 48000 Hz, 2 ch, s16")
    true

  proc alsaClose*() =
    if alsaPcm.isNil:
      return
    alsaStop.store(1)
    threadJoin(alsaThread)
    discard alsaDrainFn(alsaPcm)
    discard alsaCloseFn(alsaPcm)
    alsaPcm = nil
    unloadLib(alsaLib)
    alsaLib = nil

else:
  proc alsaOpen*(): bool = false
  proc alsaClose*() = discard
