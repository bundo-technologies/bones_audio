## bones_audio — deterministic audio interface.
##
## The public API lives here; the backend is chosen at compile time
## (`-d:bonesAudioNull` for the headless test backend, otherwise the PS3
## backend). Backends are `include`d, so every call is a direct static call
## with no runtime dispatch and no allocation after init.
##
## See docs/AUDIO_CONTRACT.md for the normative behaviour.

const
  AudioMaxVolume* = 1.0'f32
  AudioMinVolume* = 0.0'f32

type
  AudioStats* = object
    ## Diagnostics: registered clips, cues played since init and the last
    ## error (0 = ok).
    clips*: int32
    plays*: int32
    error*: int32

  AudioError* = enum
    aeOk = 0
    aeInit = 1
    aeClip = 2
    aeDevice = 3

when defined(bonesAudioNull):
  include audio_null
else:
  include audio_ps3
