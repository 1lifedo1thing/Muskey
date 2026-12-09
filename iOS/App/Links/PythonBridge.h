// The embedded Python interpreter that runs yt-dlp, seen from Swift.
#pragma once

#include <stddef.h>

/// Runs a script in JavaScriptCore and returns a malloc'd JSON string `{"output": …, "error": …}` that Python frees.
typedef char *_Nullable (*MuskeyRunJS)(const char *_Nonnull script);
typedef void (*MuskeyLog)(const char *_Nonnull text);
/// The progress of a download that yt-dlp makes itself, by the job's name.
typedef void (*MuskeyProgress)(const char *_Nonnull job, double done, double total);
/// Whether the app ended the download of a job.
typedef int (*MuskeyCancelled)(const char *_Nonnull job);

typedef struct {
    MuskeyRunJS _Nullable runJS;
    MuskeyLog _Nullable log;
    MuskeyProgress _Nullable progress;
    MuskeyCancelled _Nullable cancelled;
} MuskeyPythonCallbacks;

/// Starts the interpreter with `home` as its home and `paths` as the whole of `sys.path`. Returns NULL once it runs,
/// or a malloc'd message saying why it didn't start. Called once.
char *_Nullable muskey_python_start(const char *_Nonnull home, const char *_Nonnull const *_Nonnull paths, int count,
                                    MuskeyPythonCallbacks callbacks);

/// Calls `module.function(argument)` with a string, from any thread, and returns its string as a malloc'd copy, or a
/// JSON object with an `error` when the call raised.
char *_Nonnull muskey_python_call(const char *_Nonnull module, const char *_Nonnull function, const char *_Nonnull argument);
