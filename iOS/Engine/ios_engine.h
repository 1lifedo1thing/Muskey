#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// The iPhone's audio engine: plays one song held in memory, faster or slower like a record (varispeed), with Rubber
// Band's R3 engine in real-time mode putting the key back by −12·log2(speed) semitones on top of the key shift, as
// Muskey Player and the pitch change do on the Mac. The separated instruments are mixed into the song before the key
// change, and the Mac's phone stream can play in place of the song. Everything runs on the audio thread of an
// AVAudioSourceNode through me_render, which takes no lock and allocates nothing; the other calls may come from any
// thread and apply from the next render.

#define ME_STEMS 7

typedef struct MEEngine MEEngine;

// A song decoded into memory at the engine's rate, written by a decoder thread while it plays. The engine never reads
// past the frames that me_song_set_decoded published, and waits in silence until they are there.
typedef struct MESong MESong;
MESong *me_song_create(uint64_t capacity);
float *me_song_left(MESong *song);
float *me_song_right(MESong *song);
void me_song_set_decoded(MESong *song, uint64_t frames);
// Decoding ended: `frames` is the song's length, at most the capacity.
void me_song_finish(MESong *song, uint64_t frames);
uint64_t me_song_decoded(const MESong *song);
uint64_t me_song_length(const MESong *song);
int me_song_finished(const MESong *song);
void me_song_destroy(MESong *song);

// The stems of a song in the planes of the stems cache format: 16-bit samples, plane p the left (even p) or right (odd
// p) channel of stem p / 2, each `frames` long, a sample of 32767 worth `scale` * 32767. The planes stay owned by the
// caller (a mapped file). A separator writes them a block at a time and marks what it wrote; the engine plays the stems
// only where they are marked.
typedef struct MEStems MEStems;
MEStems *me_stems_create(const int16_t *planes, uint64_t frames, float scale);
// Frames [from, to) are written: every block that lies inside them is ready.
void me_stems_mark(MEStems *stems, uint64_t from, uint64_t to);
void me_stems_mark_all(MEStems *stems);
int me_stems_ready(const MEStems *stems, uint64_t from, uint64_t to);
// The first frame at or after `from` whose block isn't ready, or the length when every block after it is.
uint64_t me_stems_first_missing(const MEStems *stems, uint64_t from);
// The first ready frame at or after `from`, or the length when none is.
uint64_t me_stems_next_ready(const MEStems *stems, uint64_t from);
double me_stems_progress(const MEStems *stems);
uint64_t me_stems_frames(const MEStems *stems);
uint32_t me_stems_block_frames(void);
void me_stems_destroy(MEStems *stems);

MEEngine *me_create(double rate);
void me_destroy(MEEngine *engine);

// The audio thread: `frames` of the output into two planar channels. `hostTime` is the output time of the first frame.
void me_render(MEEngine *engine, float *left, float *right, uint32_t frames, uint64_t hostTime);

// Plays `song` from `startFrame`, paused. The song and stems that it replaces may be destroyed once me_quiesce returns.
void me_load_song(MEEngine *engine, MESong *song, double startFrame);
// Plays the stream ring, which the stream reader fills, in place of any song.
void me_load_stream(MEEngine *engine, double positionFrames);
// From the stream to `song` at the moment that the stream plays, give or take `offsetFrames`, which an alignment of
// the two found. The song runs unheard until it plays that moment, then crosses over in 60 ms.
void me_switch_to_song(MEEngine *engine, MESong *song, double offsetFrames);
void me_unload(MEEngine *engine);
// Waits, at most a second, until no render can still hold a song or stems that a call above replaced.
void me_quiesce(MEEngine *engine);

// The stream: interleaved-free stereo at the engine's rate, about a quarter second ahead of the output.
size_t me_stream_write(MEEngine *engine, const float *left, const float *right, size_t frames);
size_t me_stream_fill(MEEngine *engine);
// Song frames that a second of the stream holds: the speed that the Mac plays at, for the stream's clock.
void me_stream_set_clock_speed(MEEngine *engine, double speed);
// Frames read from the ring so far, and the song frame that the next one plays.
uint64_t me_stream_read_index(MEEngine *engine, double *position);
// Copies up to `max` frames of what the ring holds from frame `index` on, for an alignment; returns how many.
size_t me_stream_copy(MEEngine *engine, uint64_t index, float *left, float *right, size_t max);
uint64_t me_stream_written(MEEngine *engine);

void me_play(MEEngine *engine, int playing);
// Moves the song to `frame`: a fade of 8 ms out and in while it plays, at once while it is paused.
void me_seek(MEEngine *engine, double frame);
// Repeats [start, end). An end at or before the start clears it.
void me_set_loop(MEEngine *engine, double start, double end);
// The karaoke start over: what was heard plays backwards, fast and slowing to a stop like a record pulled back by
// hand, and the song plays from `frame` under the end of it.
void me_rewind(MEEngine *engine, double frame);
void me_set_semitones(MEEngine *engine, float semitones);
void me_set_speed(MEEngine *engine, double speed);

// The stems of the song that plays, or NULL. Replaced stems may be destroyed once me_quiesce returns.
void me_set_stems(MEEngine *engine, MEStems *stems);
// On: the output plays the stems mixed by their volumes wherever they are ready. The first time in a song, when the
// stems of the moment heard aren't ready yet, the song plays whole until they are, then steps back to that moment with
// a backspin.
void me_stems_enable(MEEngine *engine, int on);
void me_stems_set_volume(MEEngine *engine, int stem, float volume);
float me_stems_level(MEEngine *engine, int stem);

typedef struct {
    // The song frame that plays at `hostTime`, and the song frames per second from then on (0 while paused).
    double position;
    double framesPerSecond;
    uint64_t hostTime;
    // The output frame that plays at `hostTime`, counted from the engine's creation, for me_meter.
    uint64_t hostFrame;
    int playing;
    // The stream plays, not the song.
    int streaming;
    // The song or the stream isn't there yet at the place that plays.
    int waiting;
    // The output plays the stems at the place that plays.
    int stemsPlaying;
    // The moment of the first stems step-back is still to come (the stems of the moment heard aren't ready).
    int stemsAwaiting;
    // The song frame that the output steps back to once its stems are there.
    double stemsAwaitedFrame;
    // The stems of that frame are there; the app fades the song out and moves it back to that frame.
    int stemsArrived;
    uint32_t ends;
    uint32_t spins;
    uint32_t seeksDone;
    uint64_t underruns;
    uint64_t renders;
} MEState;
MEState me_state(MEEngine *engine);
// Seeks asked for so far; me_state's seeksDone reaches it once the last one is heard.
uint32_t me_seeks_asked(MEEngine *engine);

// How loud the output plays, for the waveform's motion. `level` is the loudness of the output (an RMS from 0 to 1,
// rising at once and falling over about a quarter of a second). `pulse` jumps from 0 to 1 when the sound gets louder
// than it was over the last half second by 1 dB to 6 dB, as a beat or a hit does, then falls to a third every 120 ms.
typedef struct {
    float level;
    float pulse;
} MEMeter;
// The meter of the output frame `frame` (me_state's hostFrame and the frames played since hostTime), from the last
// three seconds or so of the output. A later frame gets the newest meter.
MEMeter me_meter(MEEngine *engine, double frame);

// Changes the tempo by `timeRatio` (1.25 makes it a quarter longer) and the pitch by `pitchScale` offline with Rubber
// Band's R3 engine, then limits its peaks as the live output does. `progress` gets the part done and stops the render
// when it returns 0. Returns the frames in the two buffers, which go back through me_render_free, or 0 when stopped.
size_t me_render_offline(const float *left, const float *right, size_t frames, double rate, double timeRatio,
                         double pitchScale, float **outLeft, float **outRight, int (*progress)(void *context, double done),
                         void *context);
void me_render_free(float *samples);

#ifdef __cplusplus
}
#endif
