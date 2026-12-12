## Headless backend: records calls so tests can assert behaviour without a
## device. Used with `-d:bonesAudioNull`.

type NullCue = object
  files: seq[string]
  gain: float32

var
  nullReady = false
  nullStats = AudioStats()
  nullCues: seq[NullCue]
  nullMusic: string
  nullMaster = 1.0'f32
  nullSfx = 0.9'f32
  nullMusicVolume = 0.55'f32

proc audioInit*(root: string): bool =
  nullCues = @[]
  nullStats = AudioStats()
  nullMusic = ""
  nullReady = true
  true

proc audioCue*(index: int, gain: float32, files: openArray[string]): bool =
  if not nullReady or index < 0 or files.len == 0:
    nullStats.error = ord(aeCue)
    return false
  while nullCues.len <= index:
    nullCues.add NullCue()
  nullCues[index] = NullCue(files: @files, gain: gain)
  nullStats.cues = int32(nullCues.len)
  true

proc audioPlay*(cue: int) =
  if nullReady and cue >= 0 and cue < nullCues.len and nullCues[cue].files.len > 0:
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
proc audioCueFiles*(index: int): seq[string] =
  if index >= 0 and index < nullCues.len: nullCues[index].files else: @[]
