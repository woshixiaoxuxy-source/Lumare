#pragma once
#include <stdbool.h>
#include <stdint.h>

// Single process-wide session. Call on the main thread. Copy borrowed
// strings before the next mutating call. 0 = success, otherwise see lr_error.
int32_t lr_begin(const char *directory, int32_t fps, bool systemAudio, bool mic, int32_t countdown);
const char *lr_path(void);
const char *lr_error(void);
uint64_t lr_id(void);
int32_t lr_event(uint64_t id, int32_t event);
int32_t lr_state(void);
int32_t lr_audio(void);

typedef struct { int32_t width, height; } LRSize;
LRSize lr_dimensions(int32_t width, int32_t height);

// Independent read-only check, may run off the main thread.
// -1 = unavailable, otherwise bit 0 video samples, bit 1 audio samples.
int32_t lr_movie_tracks(const char *path);
