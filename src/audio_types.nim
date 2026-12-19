## Shared types and fixed limits for the bones_audio mixer and its device
## backends. Keeping them in one module lets the mixer, the decoders and every
## device agree without importing each other.

import std/atomics

const
  AudioRate* = 48000           ## mixer rate: 48 kHz
  AudioChannels* = 2           ## mixer layout: interleaved stereo
  AudioBytesPerFrame* = AudioChannels * sizeof(float32)

  ## Fixed resources (see docs/AUDIO_CONTRACT.md §1.1).
  MaxCues* = 64
  MaxVariants* = 4
  MaxVoices* = 24
  QueueSize* = 64

  ## Clip/voice API (see docs/AUDIO_CONTRACT.md §7).
  MaxClips* = 64
  MaxClipVoices* = 32

  ## Music ring buffer, in stereo frames.
  MusicRingFrames* = 131072
  MusicChunkFrames* = 4096
  MusicFillFrames* = 96000
  MusicRefillFrames* = 48000
  MusicNameMax* = 64

  RootMax* = 256

  ## One render quantum handed to a device. Devices that need s16 convert a
  ## chunk at a time; the buffer lives in the mixer, not on the stack.
  RenderChunkFrames* = 2048

type
  AudioClipId* = int32   ## opaque clip handle; 0 is invalid
  AudioVoiceId* = int32  ## opaque voice handle; 0 is invalid

  AudioStats* = object
    ## Diagnostics: registered cues (highest index + 1), successful plays and
    ## the last error (0 = ok).
    cues*: int32
    plays*: int32
    error*: int32

  AudioError* = enum
    aeOk = 0
    aeInit = 1
    aeCue = 2
    aeDevice = 3

  AudioClip* = object
    ## Predecoded PCM, interleaved stereo f32 at AudioRate.
    samples*: ptr UncheckedArray[float32]
    frames*: uint32

  AudioCue* = object
    clips*: array[MaxVariants, AudioClip]
    count*: Atomic[int32]   ## published variant count; 0 = silent
    next*: int32           ## round-robin cursor (audio thread)
    gain*: float32

  AudioVoice* = object
    clip*: ptr AudioClip
    position*: uint32
    serial*: uint32
    gain*: float32
    active*: int32
