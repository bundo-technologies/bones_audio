## Tiny OS-thread wrapper for device backends.
##
## We do not use Nim's thread runtime: device threads run a fixed render loop
## that never allocates or touches ref-counted memory, and the PS3/newlib and
## Windows paths need their own entry conventions. POSIX uses pthreads,
## Windows uses CreateThread.

when defined(windows):
  type
    AudioThread* = object
      handle*: pointer
    AudioThreadProc* = proc (arg: pointer): uint32 {.stdcall.}

  proc createThread(attributes: pointer, stackSize: uint, start: AudioThreadProc,
                    arg: pointer, flags: uint32,
                    threadId: ptr uint32): pointer
    {.importc: "CreateThread", header: "<windows.h>", stdcall.}
  proc waitForSingleObject(handle: pointer, milliseconds: uint32): uint32
    {.importc: "WaitForSingleObject", header: "<windows.h>", stdcall.}
  proc closeHandle(handle: pointer): int32
    {.importc: "CloseHandle", header: "<windows.h>", stdcall.}

  proc threadStart*(thread: var AudioThread, fn: AudioThreadProc,
                    arg: pointer): bool =
    thread.handle = createThread(nil, 0, fn, arg, 0, nil)
    thread.handle != nil

  proc threadJoin*(thread: var AudioThread) =
    if thread.handle != nil:
      discard waitForSingleObject(thread.handle, 0xFFFFFFFF'u32)
      discard closeHandle(thread.handle)
      thread.handle = nil

else:
  type
    AudioThread* = object
      handle*: culong
    AudioThreadProc* = proc (arg: pointer): pointer {.cdecl.}

  proc pthreadCreate(thread: ptr culong, attributes: pointer,
                     start: AudioThreadProc, arg: pointer): cint
    {.importc: "pthread_create", header: "<pthread.h>".}
  proc pthreadJoin(thread: culong, ret: ptr pointer): cint
    {.importc: "pthread_join", header: "<pthread.h>".}

  proc threadStart*(thread: var AudioThread, fn: AudioThreadProc,
                    arg: pointer): bool =
    pthreadCreate(addr thread.handle, nil, fn, arg) == 0

  proc threadJoin*(thread: var AudioThread) =
    discard pthreadJoin(thread.handle, nil)
