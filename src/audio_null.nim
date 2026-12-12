## Headless backend: records calls so tests can assert behaviour without a
## device. Used with `-dBonesAudioNull`.

var
  nullReady = false
  nullStats = AudioStats()
  nullClips: seq[string]
  nullMusic: string
  nullMaster = 1.0'f32
  nullSfx = 0.9'f32
  nullMusicVolume = 0.55'f32

proc audioInit*(root: string): bool =
  nullClips = @[]
  nullStats = AudioStats()
  nullMusic = ""
  nullReady = true
  true

proc audioClip*(index: int, file: string): bool =
  if not nullReady or index < 0 or file.len == 0:
    nullStats.error = ord(aeClip)
    return false
  while nullClips.len <= index:
    nullClips.add ""
  nullClips[index] = file
  nullStats.clips = int32(nullClips.len)
  true

proc audioPlay*(cue: int) =
  if nullReady and cue >= 0 and cue < nullClips.len and nullClips[cue].len > 0:
    nullStats.plays += 1

proc audioMusic*(name: string) =
  if nullReady:
    nullMusic = name

proc audioUpdate*() =
  discard

proc audioSetMasterVolume*(volume: float) =
  nullMaster = clamp(volume, AudioMinVolume, AudioMaxVolume).float32

proc audioSetSfxVolume*(volume: float) =
  nullSfx = clamp(volume, AudioMinVolume, AudioMaxVolume).float32

proc audioSetMusicVolume*(volume: float) =
  nullMusicVolume = clamp(volume, AudioMinVolume, AudioMaxVolume).float32

proc audioGetMasterVolume*(): float = float(nullMaster)
proc audioGetSfxVolume*(): float = float(nullSfx)
proc audioGetMusicVolume*(): float = float(nullMusicVolume)

proc audioReady*(): bool = nullReady

proc audioShutdown*() =
  nullReady = false
  nullMusic = ""

proc audioStats*(): AudioStats = nullStats
proc audioLastError*(): AudioError = cast[AudioError](nullStats.error)
proc audioCurrentMusic*(): string = nullMusic
