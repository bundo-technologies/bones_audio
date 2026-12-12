#ifndef BONES_AUDIO_H
#define BONES_AUDIO_H

/* bones_audio public C ABI.
 *
 * The canonical API is defined in Nim (src/bones_audio.nim). This header is
 * the shared contract for the C backends: it fixes the entry-point names, the
 * clip registration model (the caller owns the cue table) and the volume
 * range (0.0 .. 1.0).
 */

#ifdef __cplusplus
extern "C" {
#endif

/* Starts the device and clears the clip table. Returns 1 on success. */
int ba_init(const char *root);

/* Registers and loads one clip. `index` is the caller's cue id; `file` is a
 * file name under `root` (for example "coin.wav"). Returns 1 on success. */
int ba_clip(int index, const char *file);

/* Plays a registered cue. Unknown or unloaded cues are ignored. */
void ba_play(int cue);

/* Starts a music track by file stem under root/music ("""" or NULL stops). */
void ba_music(const char *name);

/* Pumps the music stream and the voice pool. Call once per game tick. */
void ba_update(void);

void ba_set_master_volume(float volume);
void ba_set_sfx_volume(float volume);
void ba_set_music_volume(float volume);
float ba_get_master_volume(void);
float ba_get_sfx_volume(void);
float ba_get_music_volume(void);

/* 1 when the device is up and audio may be played. */
int ba_ready(void);

void ba_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif /* BONES_AUDIO_H */
