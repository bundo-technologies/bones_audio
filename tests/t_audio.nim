## Headless checks for bones_audio: clip registration, playback counting,
## music state and volume clamping.

import bones_audio

doAssert not audioReady()

doAssert audioInit("assets/audio")
doAssert audioReady()

# The caller owns the cue table.
doAssert audioClip(0, "coin.wav")
doAssert audioClip(3, "doorOpen.wav")
doAssert audioStats().clips == 4          # indices 0..3, gaps stay empty

# Unknown or empty slots are ignored.
audioPlay(0)
audioPlay(1)
audioPlay(9)
doAssert audioStats().plays == 1

# Music state replaces the current track.
audioMusic("spring1")
doAssert audioCurrentMusic() == "spring1"
audioMusic("")
doAssert audioCurrentMusic() == ""

# Volumes clamp to [0, 1].
audioSetMasterVolume(2.5)
doAssert audioGetMasterVolume() == 1.0
audioSetSfxVolume(-1.0)
doAssert audioGetSfxVolume() == 0.0
audioSetMusicVolume(0.5)
doAssert audioGetMusicVolume() == 0.5

audioShutdown()
doAssert not audioReady()

echo "bones_audio: headless checks OK"
