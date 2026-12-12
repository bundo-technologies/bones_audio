## Headless checks for bones_audio: cue registration (name, variants and
## per-cue gain), playback counting, music state and volume clamping.

import bones_audio

doAssert not audioReady()

doAssert audioInit("assets/audio")
doAssert audioReady()

# The caller owns the cue table: id, per-cue gain, variant files.
doAssert audioCue(0, 0.80, ["coin.wav"])
doAssert audioCue(3, 0.86, ["wateringCan_0.wav", "wateringCan_1.wav",
                            "wateringCan_2.wav"])
doAssert audioStats().cues == 4              # indices 0..3, gaps stay empty
doAssert audioCueFiles(3).len == 3
doAssert audioCueFiles(1).len == 0

# Unknown, empty or unregistered cues are ignored.
audioPlay(0)
audioPlay(1)
audioPlay(9)
doAssert audioStats().plays == 1

# A cue needs at least one file.
doAssert not audioCue(5, 1.0, [])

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
