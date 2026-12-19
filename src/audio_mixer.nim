## Shared bones_audio mixer, in Nim.
##
## Every device backend (null, PulseAudio/ALSA/JACK/OSS, WASAPI/DirectSound/
## WinMM, PS3 cellAudio) feeds its callback from here. The mixer owns the cue
## table, the variant round-robin, the fixed voice pool, the game-thread ->
## audio-thread SPSC queue, the music ring and the volume state.
##
## No allocation happens on the audio thread: clips are decoded at registration
## time, the ring is static, and the queue holds plain indices.

import std/atomics
import audio_types
import audio_mp3

export audio_types

const
  QueueMask = uint32(QueueSize - 1)
  MusicRingMask = uint32(MusicRingFrames - 1)

type
  ClipEntry = object
    clip: AudioClip
    generation: uint32
    inUse: Atomic[int32]
    pendingFree: bool      ## game thread: samples freed on a later tick

  ClipVoice = object
    clipSlot: int32        ## set before `active` is published
    position: Atomic[uint32]     ## frames, audio thread advances
    seekRequest: Atomic[int32]   ## frame + 1, 0 = none
    gain: Atomic[uint32]         ## float bits
    pan: Atomic[uint32]          ## float bits, -1..1
    loop: Atomic[int32]
    paused: Atomic[int32]
    active: Atomic[int32]
    generation: Atomic[uint32]  ## bumped on reuse; guards late position stores

var
  gReady: Atomic[int32]
  gCueHigh: Atomic[int32]
  gStatsPlays: Atomic[int32]
  gStatsError: int32

  gRoot: string

  gCues: array[MaxCues, AudioCue]
  gPlayCounts: array[MaxCues, uint32]
  gVoices: array[MaxVoices, AudioVoice]
  gVoiceSerial: uint32

  gQueue: array[QueueSize, int32]
  gQueueHead: Atomic[uint32]
  gQueueTail: Atomic[uint32]

  gMasterVolume: Atomic[uint32]
  gSfxVolume: Atomic[uint32]
  gMusicVolume: Atomic[uint32]

  gMusicRing: array[MusicRingFrames * AudioChannels, float32]
  gMusicTemp: array[MusicChunkFrames * AudioChannels, float32]
  gMusicRead: Atomic[uint32]
  gMusicWrite: Atomic[uint32]
  gMusicActive: Atomic[int32]
  gMusicName: string
  gMusicDecoderReady: bool
  gMusicUnderruns: Atomic[uint32]
  gMusicFramesWritten: Atomic[uint32]
  gMusicFramesConsumed: Atomic[uint32]

  gRenderTemp: array[RenderChunkFrames * AudioChannels, float32]

  gFirstCueLogged: bool

  ## Clip/voice API. The audio thread reads these tables while the game thread
  ## opens/closes clips and controls voices; atomics publish the fields that
  ## cross threads (see docs/AUDIO_CONTRACT.md §7).
  gClips: array[MaxClips, ClipEntry]
  gClipVoices: array[MaxClipVoices, ClipVoice]
  gRendering: Atomic[int32]  ## 1 while the audio thread is inside a render

const
  IdSlotBits = 8
  IdSlotMask = (1 shl IdSlotBits) - 1
  IdKindClip = 0
  IdKindVoice = 1
  IdGenShift = IdSlotBits + 1

when defined(bonesAudioNull):
  ## Diagnostics for the headless backend: the caller's file names are kept so
  ## tests can assert registration without loading anything.
  var
    gCueFiles: array[MaxCues, array[MaxVariants, string]]
    gCueFileCount: array[MaxCues, int32]

proc audioLog(message: string) =
  stderr.writeLine("[ba-audio] " & message)

proc toBits(value: float32): uint32 = cast[uint32](value)
proc fromBits(bits: uint32): float32 = cast[float32](bits)

proc clampVolume(volume: float32): float32 =
  if volume < 0.0'f32: 0.0'f32
  elif volume > 1.0'f32: 1.0'f32
  else: volume

proc clampPan(pan: float32): float32 =
  if pan < -1.0'f32: -1.0'f32
  elif pan > 1.0'f32: 1.0'f32
  else: pan

# --- WAV -------------------------------------------------------------------

proc readU16(bytes: ptr UncheckedArray[uint8], offset: int): uint16 =
  uint16(bytes[offset]) or (uint16(bytes[offset + 1]) shl 8)

proc readU32(bytes: ptr UncheckedArray[uint8], offset: int): uint32 =
  uint32(bytes[offset]) or (uint32(bytes[offset + 1]) shl 8) or
    (uint32(bytes[offset + 2]) shl 16) or
    (uint32(bytes[offset + 3]) shl 24)

proc readS16(bytes: ptr UncheckedArray[uint8], offset: int): int16 =
  cast[int16](readU16(bytes, offset))

proc chunkIs(bytes: ptr UncheckedArray[uint8], offset: int,
             name: string): bool =
  bytes[offset] == uint8(ord(name[0])) and
    bytes[offset + 1] == uint8(ord(name[1])) and
    bytes[offset + 2] == uint8(ord(name[2])) and
    bytes[offset + 3] == uint8(ord(name[3]))

proc freeClip(clip: var AudioClip) =
  if not clip.samples.isNil:
    dealloc(clip.samples)
  clip.samples = nil
  clip.frames = 0

## Minimal RIFF/WAVE reader over a memory buffer: 16-bit PCM, mono or stereo,
## resampled linearly to the mixer rate. Every field is read little-endian
## explicitly so the big endian PPU gets the same result as the host.
proc loadWavMemory(data: pointer, size: int, clip: var AudioClip): bool =
  clip.samples = nil
  clip.frames = 0
  if data.isNil or size < 44:
    return false
  let bytes = cast[ptr UncheckedArray[uint8]](data)
  if not (chunkIs(bytes, 0, "RIFF") and chunkIs(bytes, 8, "WAVE")):
    return false

  var fmtOffset = -1
  var fmtSize = 0
  var dataOffset = -1
  var dataSize = 0
  var offset = 12
  while offset + 8 <= size:
    let chunkSize = readU32(bytes, offset + 4)
    let payload = offset + 8
    if chunkSize > uint32(size - payload):
      break
    if chunkIs(bytes, offset, "fmt "):
      fmtOffset = payload
      fmtSize = int(chunkSize)
    elif chunkIs(bytes, offset, "data"):
      dataOffset = payload
      dataSize = int(chunkSize)
    offset = payload + int(chunkSize) + (int(chunkSize) and 1)

  if fmtOffset < 0 or fmtSize < 16 or dataOffset < 0 or dataSize == 0:
    return false

  let formatTag = readU16(bytes, fmtOffset)
  let channels = int(readU16(bytes, fmtOffset + 2))
  let sampleRate = int(readU32(bytes, fmtOffset + 4))
  let blockAlign = readU16(bytes, fmtOffset + 12)
  let bits = readU16(bytes, fmtOffset + 14)
  if formatTag != 1 or (channels != 1 and channels != 2) or bits != 16 or
     sampleRate == 0 or blockAlign == 0:
    return false

  let sourceFrames = dataSize div (channels * 2)
  if sourceFrames == 0:
    return false

  let outputFrames =
    if sampleRate == AudioRate: sourceFrames
    else: int((uint64(sourceFrames) * uint64(AudioRate) +
               uint64(sampleRate) - 1) div uint64(sampleRate))
  if outputFrames == 0:
    return false

  let samples = cast[ptr UncheckedArray[float32]](
    alloc0(outputFrames * AudioChannels * sizeof(float32)))
  if samples.isNil:
    return false

  for i in 0 ..< outputFrames:
    var sourceFrame: int
    var fraction = 0.0'f32
    if sampleRate == AudioRate:
      sourceFrame = i
    else:
      let scaled = uint64(i) * uint64(sampleRate)
      sourceFrame = int(scaled div uint64(AudioRate))
      fraction = float32(scaled mod uint64(AudioRate)) / float32(AudioRate)
    if sourceFrame >= sourceFrames:
      sourceFrame = sourceFrames - 1

    let frameOffset = dataOffset + sourceFrame * channels * 2
    let l0 = float32(readS16(bytes, frameOffset)) / 32768.0'f32
    let r0 =
      if channels > 1: float32(readS16(bytes, frameOffset + 2)) / 32768.0'f32
      else: l0
    var left = l0
    var right = r0
    if fraction > 0.0'f32 and sourceFrame + 1 < sourceFrames:
      let nextOffset = frameOffset + channels * 2
      let l1 = float32(readS16(bytes, nextOffset)) / 32768.0'f32
      let r1 =
        if channels > 1: float32(readS16(bytes, nextOffset + 2)) / 32768.0'f32
        else: l1
      left += (l1 - left) * fraction
      right += (r1 - right) * fraction

    samples[i * AudioChannels] = left
    samples[i * AudioChannels + 1] = right

  clip.samples = samples
  clip.frames = uint32(outputFrames)
  true

proc loadWav(path: string, clip: var AudioClip): bool =
  var bytes: string
  try:
    bytes = readFile(path)
  except CatchableError:
    return false
  if bytes.len == 0:
    return false
  loadWavMemory(addr bytes[0], bytes.len, clip)

# --- cue table -------------------------------------------------------------

proc freeAllCues() =
  for cue in 0 ..< MaxCues:
    let count = gCues[cue].count.load(moAcquire)
    for variant in 0 ..< int(count):
      freeClip(gCues[cue].clips[variant])
    gCues[cue].count.store(0)
    gCues[cue].next = 0
    gCues[cue].gain = 0.0'f32
    gPlayCounts[cue] = 0

proc resetState() =
  for slot in 0 ..< MaxClips:
    freeClip(gClips[slot].clip)
    gClips[slot].inUse.store(0)
    gClips[slot].pendingFree = false
    gClips[slot].generation = 0
  for voice in 0 ..< MaxClipVoices:
    gClipVoices[voice] = ClipVoice()
  gRendering.store(0)
  freeAllCues()
  for voice in 0 ..< MaxVoices:
    gVoices[voice] = AudioVoice()
  gVoiceSerial = 0
  gQueueHead.store(0)
  gQueueTail.store(0)
  gMasterVolume.store(toBits(1.0'f32))
  gSfxVolume.store(toBits(0.90'f32))
  gMusicVolume.store(toBits(0.55'f32))
  gMusicRead.store(0)
  gMusicWrite.store(0)
  gMusicActive.store(0)
  gMusicUnderruns.store(0)
  gMusicFramesWritten.store(0)
  gMusicFramesConsumed.store(0)
  gMusicName = ""
  gMusicDecoderReady = false
  gCueHigh.store(0)
  gStatsPlays.store(0)
  gStatsError = 0
  gFirstCueLogged = false
  when defined(bonesAudioNull):
    for cue in 0 ..< MaxCues:
      gCueFileCount[cue] = 0
      for variant in 0 ..< MaxVariants:
        gCueFiles[cue][variant] = ""

proc mixerInit*(root: string): bool =
  resetState()
  gRoot = root
  gReady.store(1)
  true

proc mixerReady*(): bool = gReady.load() != 0

proc mixerCue*(index: int, gain: float32,
               files: openArray[string]): bool =
  if gReady.load() == 0:
    return false
  if index < 0 or index >= MaxCues:
    audioLog("cue " & $index & " out of range (max " & $MaxCues & ")")
    gStatsError = ord(aeCue)
    return false
  if files.len == 0:
    gStatsError = ord(aeCue)
    return false

  var variants = files.len
  if variants > MaxVariants:
    audioLog("cue " & $index & ": " & $variants & " variants capped at " &
             $MaxVariants)
    variants = MaxVariants

  # Re-registration replaces the previous clips.
  let previous = gCues[index].count.load(moAcquire)
  for variant in 0 ..< int(previous):
    freeClip(gCues[index].clips[variant])

  var loaded = 0
  when defined(bonesAudioNull):
    # Headless: no file IO, every named variant counts as registered.
    for variant in 0 ..< variants:
      if files[variant].len > 0:
        inc loaded
  else:
    for variant in 0 ..< variants:
      if files[variant].len == 0:
        continue
      let path = gRoot & "/" & files[variant]
      if loadWav(path, gCues[index].clips[loaded]):
        inc loaded
      else:
        audioLog("cue " & $index & ": missing " & path)

  gCues[index].gain = gain
  gCues[index].next = 0
  gCues[index].count.store(int32(loaded), moRelease)
  if loaded > 0:
    let high = index + 1
    if high > int(gCueHigh.load()):
      gCueHigh.store(int32(high))
    when defined(bonesAudioNull):
      gCueFileCount[index] = int32(min(variants, loaded))
      for variant in 0 ..< int(gCueFileCount[index]):
        gCueFiles[index][variant] = files[variant]
  loaded > 0

proc mixerPlay*(cue: int) =
  if gReady.load() == 0:
    return
  if cue < 0 or cue >= MaxCues:
    return
  if gCues[cue].count.load(moAcquire) <= 0:
    return

  if not gFirstCueLogged:
    gFirstCueLogged = true
    audioLog("first cue " & $cue)
  inc gPlayCounts[cue]
  discard gStatsPlays.fetchAdd(1)

  let head = gQueueHead.load(moRelaxed)
  let tail = gQueueTail.load(moAcquire)
  let next = (head + 1) and QueueMask
  if next == tail:
    return
  gQueue[int(head)] = int32(cue)
  gQueueHead.store(next, moRelease)

# --- clip and voice API ----------------------------------------------------

proc makeId(kind: int, slot: int, generation: uint32): int32 =
  int32((generation shl IdGenShift) or (uint32(kind) shl IdSlotBits) or
        uint32(slot))

proc idSlot(id: int32): int = int(uint32(id) and uint32(IdSlotMask))
proc idKind(id: int32): int = int((uint32(id) shr IdSlotBits) and 1)
proc idGeneration(id: int32): uint32 = uint32(id) shr IdGenShift

proc nextGeneration(generation: var uint32): uint32 =
  inc generation
  let limit = uint32(high(int32)) shr IdGenShift
  if generation == 0 or generation > limit:
    generation = 1
  generation

proc validClipSlot(id: AudioClipId): int =
  if id <= 0 or idKind(id) != IdKindClip:
    return -1
  let slot = idSlot(id)
  if slot >= MaxClips:
    return -1
  if gClips[slot].inUse.load(moAcquire) == 0 or
     gClips[slot].generation != idGeneration(id):
    return -1
  slot

proc voiceSlotForId(id: AudioVoiceId): int =
  if id <= 0 or idKind(id) != IdKindVoice:
    return -1
  let slot = idSlot(id)
  if slot >= MaxClipVoices or
     gClipVoices[slot].generation.load(moAcquire) != idGeneration(id):
    return -1
  slot

proc activeVoiceSlot(id: AudioVoiceId): int =
  let slot = voiceSlotForId(id)
  if slot >= 0 and gClipVoices[slot].active.load(moAcquire) != 0:
    slot
  else:
    -1

## Frees clips closed while the audio thread might still have been reading
## them. Called from the game thread (update/API calls), never from the audio
## callback.
proc freePendingClips() =
  if gRendering.load(moAcquire) != 0:
    return
  for slot in 0 ..< MaxClips:
    if gClips[slot].pendingFree:
      freeClip(gClips[slot].clip)
      gClips[slot].pendingFree = false

proc mixerClipOpenMemory*(data: pointer, size: int): AudioClipId =
  if gReady.load() == 0 or data.isNil or size <= 0:
    return 0
  freePendingClips()

  var clip: AudioClip
  let bytes = cast[ptr UncheckedArray[uint8]](data)
  let loaded =
    if size >= 12 and chunkIs(bytes, 0, "RIFF") and chunkIs(bytes, 8, "WAVE"):
      loadWavMemory(data, size, clip)
    else:
      mp3DecodeMemory(data, size, clip)
  if not loaded:
    audioLog("clip: could not decode " & $size & " bytes")
    return 0

  var slot = -1
  for i in 0 ..< MaxClips:
    if gClips[i].inUse.load(moAcquire) == 0 and not gClips[i].pendingFree:
      slot = i
      break
  if slot < 0:
    freeClip(clip)
    audioLog("clip table full (" & $MaxClips & ")")
    return 0

  let generation = nextGeneration(gClips[slot].generation)
  gClips[slot].clip = clip
  gClips[slot].inUse.store(1, moRelease)
  result = makeId(IdKindClip, slot, generation)

proc mixerClipOpenFile*(path: string): AudioClipId =
  var bytes: string
  try:
    bytes = readFile(path)
  except CatchableError:
    audioLog("clip: cannot read " & path)
    return 0
  if bytes.len == 0:
    return 0
  mixerClipOpenMemory(addr bytes[0], bytes.len)

proc mixerClipClose*(clip: AudioClipId) =
  let slot = validClipSlot(clip)
  if slot < 0:
    return
  # Stop every voice that references this clip before retiring its samples.
  for voice in 0 ..< MaxClipVoices:
    if gClipVoices[voice].active.load(moAcquire) != 0 and
       int(gClipVoices[voice].clipSlot) == slot:
      gClipVoices[voice].active.store(0, moRelease)
  gClips[slot].inUse.store(0, moRelease)
  if gRendering.load(moAcquire) == 0:
    freeClip(gClips[slot].clip)
    gClips[slot].pendingFree = false
  else:
    gClips[slot].pendingFree = true

proc mixerVoicePlay*(clip: AudioClipId, gain: float32, pan: float32,
                     loop: bool): AudioVoiceId =
  if gReady.load() == 0:
    return 0
  let clipSlot = validClipSlot(clip)
  if clipSlot < 0:
    return 0
  var slot = -1
  for i in 0 ..< MaxClipVoices:
    if gClipVoices[i].active.load(moAcquire) == 0:
      slot = i
      break
  if slot < 0:
    return 0

  var generation = gClipVoices[slot].generation.load()
  discard nextGeneration(generation)
  gClipVoices[slot].generation.store(generation, moRelease)
  gClipVoices[slot].clipSlot = int32(clipSlot)
  gClipVoices[slot].position.store(0)
  gClipVoices[slot].seekRequest.store(0)
  gClipVoices[slot].gain.store(toBits(clampVolume(gain)))
  gClipVoices[slot].pan.store(toBits(clampPan(pan)))
  gClipVoices[slot].loop.store(if loop: 1 else: 0)
  gClipVoices[slot].paused.store(0)
  gClipVoices[slot].active.store(1, moRelease)
  result = makeId(IdKindVoice, slot, generation)

proc mixerVoiceSetGain*(voice: AudioVoiceId, gain: float32) =
  let slot = voiceSlotForId(voice)
  if slot >= 0:
    gClipVoices[slot].gain.store(toBits(clampVolume(gain)))

proc mixerVoiceSetPan*(voice: AudioVoiceId, pan: float32) =
  let slot = voiceSlotForId(voice)
  if slot >= 0:
    gClipVoices[slot].pan.store(toBits(clampPan(pan)))

proc mixerVoiceSetLoop*(voice: AudioVoiceId, loop: bool) =
  let slot = voiceSlotForId(voice)
  if slot >= 0:
    gClipVoices[slot].loop.store(if loop: 1 else: 0)

proc mixerVoicePause*(voice: AudioVoiceId) =
  let slot = activeVoiceSlot(voice)
  if slot >= 0:
    gClipVoices[slot].paused.store(1, moRelease)

proc mixerVoiceResume*(voice: AudioVoiceId) =
  let slot = voiceSlotForId(voice)
  if slot >= 0:
    gClipVoices[slot].paused.store(0, moRelease)

proc mixerVoiceStop*(voice: AudioVoiceId) =
  let slot = voiceSlotForId(voice)
  if slot >= 0:
    gClipVoices[slot].active.store(0, moRelease)

proc mixerVoiceSeek*(voice: AudioVoiceId, frame: uint32) =
  let slot = voiceSlotForId(voice)
  if slot >= 0:
    let clamped = min(frame, uint32(high(int32) - 1))
    gClipVoices[slot].seekRequest.store(int32(clamped) + 1)

proc mixerVoiceIsPlaying*(voice: AudioVoiceId): bool =
  let slot = voiceSlotForId(voice)
  slot >= 0 and gClipVoices[slot].active.load(moAcquire) != 0 and
    gClipVoices[slot].paused.load(moAcquire) == 0

proc mixerVoicePosition*(voice: AudioVoiceId): uint32 =
  let slot = voiceSlotForId(voice)
  if slot >= 0: gClipVoices[slot].position.load(moAcquire) else: 0'u32

proc mixerVoiceCountActive*(): int =
  for voice in 0 ..< MaxClipVoices:
    if gClipVoices[voice].active.load(moAcquire) != 0:
      inc result

proc mixerVoiceActiveId*(slot: int): AudioVoiceId =
  if slot < 0 or slot >= MaxClipVoices:
    return 0
  if gClipVoices[slot].active.load(moAcquire) == 0:
    return 0
  makeId(IdKindVoice, slot, gClipVoices[slot].generation.load(moAcquire))

# --- music stream ----------------------------------------------------------

proc musicFreeFrames(): uint32 =
  let used = gMusicWrite.load(moRelaxed) - gMusicRead.load(moAcquire)
  if used >= uint32(MusicRingFrames):
    return 0
  uint32(MusicRingFrames) - used

proc musicWriteFrames(samples: ptr UncheckedArray[float32],
                      frames: uint32): uint32 =
  let write = gMusicWrite.load(moRelaxed)
  var count = frames
  let free = musicFreeFrames()
  if count > free:
    count = free
  if count == 0:
    return 0

  let position = int(write and MusicRingMask)
  let first = min(int(count), MusicRingFrames - position)
  copyMem(addr gMusicRing[position * AudioChannels],
          addr samples[0], first * AudioChannels * sizeof(float32))
  if int(count) > first:
    copyMem(addr gMusicRing[0],
            addr samples[first * AudioChannels],
            (int(count) - first) * AudioChannels * sizeof(float32))
  gMusicWrite.store(write + count, moRelease)
  discard gMusicFramesWritten.fetchAdd(count)
  count

proc musicStopInternal() =
  gMusicActive.store(0, moRelease)
  when not defined(bonesAudioNull):
    if gMusicDecoderReady:
      mp3Close()
      gMusicDecoderReady = false
  gMusicName = ""

proc musicFill(target: uint32) =
  when not defined(bonesAudioNull):
    if not gMusicDecoderReady:
      return
    var guard = 0
    while musicFreeFrames() > 0 and
          (gMusicWrite.load(moRelaxed) - gMusicRead.load(moAcquire)) < target and
          guard < 256:
      inc guard
      let frames = mp3Read(
        cast[ptr UncheckedArray[float32]](addr gMusicTemp[0]),
        uint32(MusicChunkFrames))
      if frames == 0:
        break
      if musicWriteFrames(
           cast[ptr UncheckedArray[float32]](addr gMusicTemp[0]), frames) == 0:
        break
  else:
    discard

proc mixerMusic*(name: string) =
  if gReady.load() == 0:
    return
  if name.len == 0 or name == "none":
    if gMusicActive.load() != 0 or gMusicName.len > 0:
      musicStopInternal()
      audioLog("music stopped")
    return
  if gMusicActive.load() != 0 and gMusicName == name:
    return

  musicStopInternal()
  when defined(bonesAudioNull):
    gMusicName = name
    gMusicActive.store(1)
  else:
    let path = gRoot & "/music/" & name & ".mp3"
    if not mp3Open(path):
      audioLog("music " & name & " unavailable")
      return
    gMusicDecoderReady = true
    gMusicRead.store(0)
    gMusicWrite.store(0)
    gMusicName = name
    musicFill(uint32(MusicFillFrames))
    if (gMusicWrite.load() - gMusicRead.load()) == 0:
      audioLog("music " & name & " decoded no frames")
      musicStopInternal()
      return
    gMusicActive.store(1, moRelease)
    audioLog("music " & name)

proc mixerUpdate*() =
  if gReady.load() == 0:
    return
  freePendingClips()
  if gMusicActive.load() == 0:
    return
  if (gMusicWrite.load(moRelaxed) - gMusicRead.load(moRelaxed)) <
      uint32(MusicRefillFrames):
    musicFill(uint32(MusicFillFrames))

# --- audio thread ----------------------------------------------------------

proc startVoice(cueIndex: int32) =
  if cueIndex < 0 or cueIndex >= int32(MaxCues):
    return
  let count = gCues[int(cueIndex)].count.load(moAcquire)
  if count <= 0:
    return

  let variant = int(gCues[int(cueIndex)].next mod count)
  inc gCues[int(cueIndex)].next
  let clip = addr gCues[int(cueIndex)].clips[variant]

  var slot = -1
  for i in 0 ..< MaxVoices:
    if gVoices[i].active == 0:
      slot = i
      break
  if slot < 0:
    var oldest = high(uint32)
    for i in 0 ..< MaxVoices:
      if gVoices[i].serial < oldest:
        oldest = gVoices[i].serial
        slot = i
  if slot < 0:
    return

  inc gVoiceSerial
  gVoices[slot].clip = clip
  gVoices[slot].position = 0
  gVoices[slot].serial = gVoiceSerial
  gVoices[slot].gain = gCues[int(cueIndex)].gain
  gVoices[slot].active = 1

proc drainQueue() =
  var tail = gQueueTail.load(moRelaxed)
  let head = gQueueHead.load(moAcquire)
  while tail != head:
    let cue = gQueue[int(tail and QueueMask)]
    tail = tail + 1
    startVoice(cue)
  gQueueTail.store(tail, moRelease)

proc mixClipVoices(dest: ptr UncheckedArray[float32], frames: uint32,
                   master, sfx: float32) =
  for voice in 0 ..< MaxClipVoices:
    if gClipVoices[voice].active.load(moAcquire) == 0:
      continue
    let clipSlot = int(gClipVoices[voice].clipSlot)
    if clipSlot < 0 or clipSlot >= MaxClips or
       gClips[clipSlot].inUse.load(moAcquire) == 0:
      gClipVoices[voice].active.store(0, moRelease)
      continue

    let seek = gClipVoices[voice].seekRequest.load(moRelaxed)
    if seek > 0:
      gClipVoices[voice].position.store(uint32(seek - 1))
      gClipVoices[voice].seekRequest.store(0)
    if gClipVoices[voice].paused.load(moAcquire) != 0:
      continue

    let clip = addr gClips[clipSlot].clip
    if clip.samples.isNil or clip.frames == 0:
      gClipVoices[voice].active.store(0, moRelease)
      continue

    let generation = gClipVoices[voice].generation.load(moRelaxed)
    let loop = gClipVoices[voice].loop.load(moRelaxed) != 0
    let gain = fromBits(gClipVoices[voice].gain.load(moRelaxed)) * sfx * master
    let pan = fromBits(gClipVoices[voice].pan.load(moRelaxed))
    let leftGain = if pan <= 0.0'f32: 1.0'f32 else: 1.0'f32 - pan
    let rightGain = if pan >= 0.0'f32: 1.0'f32 else: 1.0'f32 + pan
    var position = gClipVoices[voice].position.load(moRelaxed)
    var done = 0'u32
    while done < frames:
      if position >= clip.frames:
        if loop:
          position = 0
        else:
          gClipVoices[voice].active.store(0, moRelease)
          break
      let count = min(frames - done, clip.frames - position)
      for i in 0 ..< int(count):
        dest[(int(done) + i) * AudioChannels] +=
          clip.samples[(int(position) + i) * AudioChannels] *
            gain * leftGain
        dest[(int(done) + i) * AudioChannels + 1] +=
          clip.samples[(int(position) + i) * AudioChannels + 1] *
            gain * rightGain
      position += count
      done += count
    if gClipVoices[voice].generation.load(moRelaxed) == generation:
      gClipVoices[voice].position.store(position)

## Fills `dest` with `frames` interleaved stereo f32 frames. Runs on the device
## thread: no allocation, no locks, no Nim strings.
proc mixerRender*(dest: ptr UncheckedArray[float32], frames: uint32) =
  if dest.isNil:
    return
  discard gRendering.fetchAdd(1, moAcquireRelease)
  defer:
    discard gRendering.fetchSub(1, moRelease)
  let total = int(frames) * AudioChannels
  for i in 0 ..< total:
    dest[i] = 0.0'f32

  drainQueue()

  let master = fromBits(gMasterVolume.load(moRelaxed))
  let sfx = fromBits(gSfxVolume.load(moRelaxed))

  for v in 0 ..< MaxVoices:
    if gVoices[v].active == 0:
      continue
    let clip = gVoices[v].clip
    if clip.isNil or clip.samples.isNil:
      gVoices[v].active = 0
      continue
    if gVoices[v].position >= clip.frames:
      gVoices[v].active = 0
      continue

    let remaining = clip.frames - gVoices[v].position
    let count = min(remaining, frames)
    let gain = gVoices[v].gain * sfx * master
    let source = cast[ptr UncheckedArray[float32]](
      unsafeAddr clip.samples[int(gVoices[v].position) * AudioChannels])
    for frame in 0 ..< int(count):
      dest[frame * AudioChannels] += source[frame * AudioChannels] * gain
      dest[frame * AudioChannels + 1] +=
        source[frame * AudioChannels + 1] * gain
    gVoices[v].position += count
    if gVoices[v].position >= clip.frames:
      gVoices[v].active = 0

  mixClipVoices(dest, frames, master, sfx)

  if gMusicActive.load(moAcquire) != 0:
    let read = gMusicRead.load(moRelaxed)
    let available = gMusicWrite.load(moAcquire) - read
    let count = min(available, frames)
    let gain = fromBits(gMusicVolume.load(moRelaxed)) * master
    for i in 0 ..< int(count):
      let index = int((read + uint32(i)) and MusicRingMask)
      dest[i * AudioChannels] += gMusicRing[index * AudioChannels] * gain
      dest[i * AudioChannels + 1] +=
        gMusicRing[index * AudioChannels + 1] * gain
    if count < frames:
      discard gMusicUnderruns.fetchAdd(1)
    gMusicRead.store(read + count, moRelease)
    discard gMusicFramesConsumed.fetchAdd(count)

  for i in 0 ..< total:
    if dest[i] > 1.0'f32:
      dest[i] = 1.0'f32
    elif dest[i] < -1.0'f32:
      dest[i] = -1.0'f32

## Device helper for s16 sinks (ALSA/Pulse/OSS/WinMM): renders at most
## RenderChunkFrames per call, converting through a static buffer.
proc mixerRenderS16*(dest: ptr UncheckedArray[int16], frames: uint32) =
  var done = 0'u32
  while done < frames:
    let count = min(frames - done, uint32(RenderChunkFrames))
    mixerRender(cast[ptr UncheckedArray[float32]](addr gRenderTemp[0]), count)
    for i in 0 ..< int(count) * AudioChannels:
      let sample = gRenderTemp[i]
      dest[int(done) * AudioChannels + i] =
        int16(sample * 32767.0'f32)
    done += count

# --- volumes and diagnostics ----------------------------------------------

proc mixerSetMasterVolume*(volume: float) =
  gMasterVolume.store(toBits(clampVolume(float32(volume))))

proc mixerSetSfxVolume*(volume: float) =
  gSfxVolume.store(toBits(clampVolume(float32(volume))))

proc mixerSetMusicVolume*(volume: float) =
  gMusicVolume.store(toBits(clampVolume(float32(volume))))

proc mixerGetMasterVolume*(): float = float(fromBits(gMasterVolume.load()))
proc mixerGetSfxVolume*(): float = float(fromBits(gSfxVolume.load()))
proc mixerGetMusicVolume*(): float = float(fromBits(gMusicVolume.load()))

proc mixerStats*(): AudioStats =
  AudioStats(cues: gCueHigh.load(), plays: gStatsPlays.load(),
             error: gStatsError)

proc mixerLastError*(): AudioError = cast[AudioError](gStatsError)

proc mixerCurrentMusic*(): string = gMusicName

proc mixerCueFiles*(index: int): seq[string] =
  result = @[]
  when defined(bonesAudioNull):
    if index >= 0 and index < MaxCues:
      for variant in 0 ..< int(gCueFileCount[index]):
        result.add gCueFiles[index][variant]

proc mixerShutdown*() =
  gReady.store(0)
  musicStopInternal()
  freeAllCues()
  for slot in 0 ..< MaxClips:
    freeClip(gClips[slot].clip)
    gClips[slot].inUse.store(0)
    gClips[slot].pendingFree = false
  gCueHigh.store(0)
