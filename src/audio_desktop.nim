## Desktop device probe. Each backend is tried in a documented order and the
## first one that opens wins:
##
##   Linux:   PulseAudio -> ALSA -> JACK -> OSS
##   Windows: WASAPI -> DirectSound -> WinMM
##
## Every Linux backend dlopens its library (OSS opens /dev/dsp), so the build
## needs no device development packages and a missing server/library is just a
## failed probe. With no device, ba_init returns 0 and the game stays silent.

when defined(windows):
  import devices/[wasapi, directsound, winmm]
elif defined(linux):
  import devices/[pulse, alsa, jack, oss]
import std/os

var currentDevice = ""

## Test hook: BA_AUDIO_DEVICE=pulseaudio|alsa|jack|oss (or wasapi|directsound|
## winmm) restricts the probe to one backend. Unset means the documented order.
proc wanted(name: string): bool =
  let forced = getEnv("BA_AUDIO_DEVICE")
  forced.len == 0 or forced == name

proc deviceOpen*(): bool =
  when defined(windows):
    if wanted("wasapi") and wasapiOpen():
      currentDevice = "wasapi"
      return true
    if wanted("directsound") and directsoundOpen():
      currentDevice = "directsound"
      return true
    if wanted("winmm") and winmmOpen():
      currentDevice = "winmm"
      return true
  elif defined(linux):
    if wanted("pulseaudio") and pulseOpen():
      currentDevice = "pulseaudio"
      return true
    if wanted("alsa") and alsaOpen():
      currentDevice = "alsa"
      return true
    if wanted("jack") and jackOpen():
      currentDevice = "jack"
      return true
    if wanted("oss") and ossOpen():
      currentDevice = "oss"
      return true
  stderr.writeLine("[ba-audio] no audio device available")
  false

proc deviceClose*() =
  when defined(windows):
    case currentDevice
    of "wasapi": wasapiClose()
    of "directsound": directsoundClose()
    of "winmm": winmmClose()
    else: discard
  elif defined(linux):
    case currentDevice
    of "pulseaudio": pulseClose()
    of "alsa": alsaClose()
    of "jack": jackClose()
    of "oss": ossClose()
    else: discard
  currentDevice = ""

proc deviceName*(): string = currentDevice
