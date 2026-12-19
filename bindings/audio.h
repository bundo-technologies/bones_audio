#ifndef BONES_AUDIO_H
#define BONES_AUDIO_H

/* bones_audio public C ABI.
 *
 * The canonical API is defined in Nim (src/bones_audio.nim). This header is
 * the shared contract for the C backends: it fixes the entry-point names, the
 * cue registration model (the caller owns the cue table) and the volume
 * range (0.0 .. 1.0).
 */

#ifdef __cplusplus
extern "C" {
#endif

/* Starts the device and clears the cue table. Returns 1 on success. */
int ba_init(const char *root);

/* Registers one cue: `index` is the caller's cue id, `gain` its per-cue
 * volume (0.0 .. 1.0, applied on top of the sfx and master gains) and
 * `files` the variants to pick from at random, as names under `root`
 * (for example "coin.wav"). A cue with more than one file plays one of them
 * round-robin. Returns 1 when at least one file loaded. */
int ba_cue(int index, float gain, const char *const *files, int count);

/* Plays a registered cue. Unknown or unloaded cues are ignored. */
void ba_play(int cue);

/* Starts a music track by file stem under root/music ("" or NULL stops). */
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

/* ---- clip and voice API (append-only addition) -------------------------
 *
 * Clips are fully decoded at open time (WAV or MP3, from a file or raw
 * bytes) and identified by an opaque int > 0. Voices play a clip with gain,
 * pan and loop, and can be controlled while they run. Invalid ids are
 * ignored (queries return 0).
 */

/* Opens a clip. Returns an opaque id > 0, or 0 on failure. */
int ba_clip_open_file(const char *path);
int ba_clip_open_memory(const void *data, int size);

/* Frees a clip and stops every voice using it. */
void ba_clip_close(int clip);

/* Starts a voice. gain is linear, pan is -1 (left) .. 1 (right), loop != 0
 * repeats. Returns an opaque id > 0, or 0 when the voice pool is full. */
int ba_voice_play(int clip, float gain, float pan, int loop);

void ba_voice_set_gain(int voice, float gain);
void ba_voice_set_pan(int voice, float pan);
void ba_voice_set_loop(int voice, int loop);
void ba_voice_pause(int voice);
void ba_voice_resume(int voice);
void ba_voice_stop(int voice);
void ba_voice_seek(int voice, unsigned int frame);

/* 1 while the voice is active and not paused. */
int ba_voice_is_playing(int voice);

/* Current position in frames (0 for an invalid id). */
unsigned int ba_voice_position(int voice);

/* Active voices for the editor: count, and the id in a voice slot (0 when
 * the slot is idle). */
int ba_voice_count_active(void);
int ba_voice_active_id(int slot);

#ifdef __cplusplus
}
#endif

#endif /* BONES_AUDIO_H */
