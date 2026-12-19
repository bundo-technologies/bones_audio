## PS3 device backend: direct cellAudio bindings, one PPU thread, event queue.
##
## The mixer is the shared Nim one; this module only owns the hardware port.
## cellAudio hands out a ring of blocks (256 frames x nChannel floats each) and
## signals an event queue as blocks are consumed. On each event we fill the
## block at readIndexAddr with mixer output.
##
## Without the PSL1GHT SDK this module is checked with `nim check` on the host
## only; the struct layouts mirror the PS3 headers.

when defined(ps3) or not (defined(bonesAudioNull) or defined(bonesAudioDesktop)):
  import std/atomics
  import audio_mixer
  import audio_thread

  const
    CellAudioBlockFrames = 256
    PortBlocks = 16
    EventTimeoutUsec = 100000'u64

  type
    CellAudioPortParam = object
      nChannel: uint64
      nBlock: uint64
      attr: uint64
      level: uint64

    CellAudioPortConfig = object
      readIndexAddr: ptr uint32
      status: uint64
      nChannel: uint64
      nBlock: uint64
      portSize: uint32
      portAddr: uint32

    SysEventQueue = cint
    SysEvent = object
      source: uint64
      data1: uint64
      data2: uint64
      data3: uint64

  proc cellAudioInit(): cint {.importc, header: "<cell/audio.h>", cdecl.}
  proc cellAudioQuit(): cint {.importc, header: "<cell/audio.h>", cdecl.}
  proc cellAudioPortOpen(param: ptr CellAudioPortParam,
                         portNum: ptr uint32): cint
    {.importc, header: "<cell/audio.h>", cdecl.}
  proc cellAudioPortClose(portNum: uint32): cint
    {.importc, header: "<cell/audio.h>", cdecl.}
  proc cellAudioPortStart(portNum: uint32): cint
    {.importc, header: "<cell/audio.h>", cdecl.}
  proc cellAudioPortStop(portNum: uint32): cint
    {.importc, header: "<cell/audio.h>", cdecl.}
  proc cellAudioGetPortConfig(portNum: uint32,
                              config: ptr CellAudioPortConfig): cint
    {.importc, header: "<cell/audio.h>", cdecl.}
  proc cellAudioCreateNotifyEventQueue(queue: ptr SysEventQueue,
                                       key: ptr uint64): cint
    {.importc, header: "<cell/audio.h>", cdecl.}
  proc cellAudioSetNotifyEventQueue(key: uint64): cint
    {.importc, header: "<cell/audio.h>", cdecl.}
  proc cellAudioRemoveNotifyEventQueue(key: uint64): cint
    {.importc, header: "<cell/audio.h>", cdecl.}

  proc sysEventQueueReceive(queue: SysEventQueue, event: ptr SysEvent,
                            timeout: uint64): cint
    {.importc, header: "<sys/event.h>", cdecl.}
  proc sysEventQueueDestroy(queue: SysEventQueue, flags: cint): cint
    {.importc, header: "<sys/event.h>", cdecl.}

  var
    ps3Port: uint32
    ps3EventQueue: SysEventQueue
    ps3EventKey: uint64
    ps3Stop: Atomic[int32]
    ps3Thread: AudioThread
    ps3Started: bool

  proc renderLoop(arg: pointer): pointer {.cdecl.} =
    while ps3Stop.load() == 0:
      var event: SysEvent
      if sysEventQueueReceive(ps3EventQueue, addr event,
                              EventTimeoutUsec) != 0:
        continue
      var config: CellAudioPortConfig
      if cellAudioGetPortConfig(ps3Port, addr config) < 0:
        break
      if config.readIndexAddr.isNil:
        continue
      let blockIndex = config.readIndexAddr[]
      let base = cast[ptr UncheckedArray[float32]](
        cast[pointer](uint64(config.portAddr) +
                      uint64(blockIndex) *
                        uint64(CellAudioBlockFrames * AudioChannels *
                               sizeof(float32))))
      mixerRender(base, uint32(CellAudioBlockFrames))
    nil

  proc deviceOpen*(): bool =
    if ps3Started:
      return true
    if cellAudioInit() < 0:
      stderr.writeLine("[ba-audio] cellAudioInit failed")
      return false
    var param = CellAudioPortParam(nChannel: uint64(AudioChannels),
                                   nBlock: uint64(PortBlocks),
                                   attr: 0, level: 0)
    if cellAudioPortOpen(addr param, addr ps3Port) < 0:
      stderr.writeLine("[ba-audio] cellAudioPortOpen failed")
      discard cellAudioQuit()
      return false
    if cellAudioPortStart(ps3Port) < 0:
      stderr.writeLine("[ba-audio] cellAudioPortStart failed")
      discard cellAudioPortClose(ps3Port)
      discard cellAudioQuit()
      return false

    if cellAudioCreateNotifyEventQueue(addr ps3EventQueue,
                                       addr ps3EventKey) < 0 or
       cellAudioSetNotifyEventQueue(ps3EventKey) < 0:
      stderr.writeLine("[ba-audio] cellAudio event queue failed")
      discard cellAudioPortStop(ps3Port)
      discard cellAudioPortClose(ps3Port)
      discard cellAudioQuit()
      return false

    ps3Stop.store(0)
    if not threadStart(ps3Thread, renderLoop, nil):
      discard cellAudioRemoveNotifyEventQueue(ps3EventKey)
      discard cellAudioPortStop(ps3Port)
      discard cellAudioPortClose(ps3Port)
      discard cellAudioQuit()
      return false
    ps3Started = true
    stderr.writeLine("[ba-audio] cellAudio ready: 48000 Hz, 2 ch, f32")
    true

  proc deviceClose*() =
    if not ps3Started:
      return
    ps3Started = false
    ps3Stop.store(1)
    threadJoin(ps3Thread)
    discard cellAudioRemoveNotifyEventQueue(ps3EventKey)
    discard sysEventQueueDestroy(ps3EventQueue, 0)
    discard cellAudioPortStop(ps3Port)
    discard cellAudioPortClose(ps3Port)
    discard cellAudioQuit()

  proc deviceName*(): string = "cellaudio"
else:
  proc deviceOpen*(): bool = false
  proc deviceClose*() = discard
  proc deviceName*(): string = "none"
