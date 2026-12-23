#pragma once
#include <stdint.h>

/// WinSparkle (#515), opened from the package when the application starts rather than linked: a build
/// of the source, which has none, starts without it.

typedef enum {
  /// A check, or its window, came to its end.
  PolyvibeSparkleEnded = 0,
  /// It failed, and WinSparkle said so.
  PolyvibeSparkleFailed = 1,
  /// The installer at `path` is downloaded, its signature is good, and the user wants it.
  PolyvibeSparkleInstaller = 2,
} PolyvibeSparkleEvent;

/// Called from WinSparkle's own threads. `path` is UTF-16 and lives as long as the call.
typedef void (*PolyvibeSparkleHandler)(PolyvibeSparkleEvent event, const uint16_t *path);

/// Loads the library at `library`, a whole path in UTF-16, and starts it. The other texts are UTF-8,
/// but `version` and `build`, UTF-16. 0 when the library is missing or refuses the key: nothing has
/// been started then. Once in the life of the process, from the main thread.
int polyvibe_sparkle_start(const uint16_t *library, const char *feed, const char *public_key,
                           const uint16_t *version, const uint16_t *build,
                           const char *registry_path, const char *language,
                           PolyvibeSparkleHandler handler);
void polyvibe_sparkle_set_feed(const char *feed);
/// Seconds since 1970, or -1 when it never looked.
int64_t polyvibe_sparkle_last_check(void);
/// Looks now, in a window that says what it found.
void polyvibe_sparkle_check(void);
/// Looks now, and shows a window only for a version to offer.
void polyvibe_sparkle_check_quietly(void);

/// Copies the text `name` — "ProductVersion", "FileVersion" — of the version resource of the program at
/// `path` into `text`, of `capacity` characters, ended by a zero; 0 when there is none.
int polyvibe_program_text(const uint16_t *path, const uint16_t *name, uint16_t *text, int capacity);
/// Starts the program at `path` with its command line, which outlives this process; 0 on failure.
int polyvibe_program_run(const uint16_t *path, const uint16_t *command_line);
