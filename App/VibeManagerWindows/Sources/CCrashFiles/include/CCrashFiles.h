// The small file kept when Polyvibe stops dead (#905), while the detailed log is on. It is never
// written by the process that is falling, but by one of two others (CrashHelper/crash_helper.c):
// - `PolyvibeCrash.exe`, started with the setting, which waits. The application's last filter tells
//   it, and waits for it to be done;
// - `PolyvibeCrash.dll`, which Windows Error Reporting loads in WerFault.exe, for the ends that reach
//   no filter (a fail-fast; a stack that is full may not). Windows does not take every crash: it comes second.
// This part, in the application, says where to write and calls them.
#ifndef C_CRASH_FILES_H
#define C_CRASH_FILES_H

#include <stdint.h>

#define POLYVIBE_CRASH_MAGIC 0x48435650u  // "PVCH"
#define POLYVIBE_CRASH_FOLDER_LENGTH 1024

/// What the helpers read in the memory of the process that stopped.
typedef struct {
  uint32_t magic;
  /// The structure's own size: a helper of another version reads nothing.
  uint32_t size;
  /// Not zero while a file is wanted: zero again once it is written.
  volatile int32_t is_on;
  /// The thread that stopped, and its `EXCEPTION_POINTERS`: for the .exe, which Windows tells nothing.
  uint32_t thread;
  uint64_t exception;
  uint16_t folder[POLYVIBE_CRASH_FOLDER_LENGTH];
} PolyvibeCrashContext;

/// Who keeps the file of a crash.
typedef enum {
  POLYVIBE_CRASH_NOBODY = 0,
  /// The helper could not be started: many crashes will leave nothing.
  POLYVIBE_CRASH_WINDOWS_ALONE = 1,
  POLYVIBE_CRASH_HELPER = 2,
} PolyvibeCrashKeeper;

/// From now on, a crash leaves a file in `folder`. `module` is the full path of the .dll, the .exe
/// being beside it.
PolyvibeCrashKeeper polyvibe_crash_files_start(const uint16_t *module, const uint16_t *folder);
/// No file from now on, no helper, and nothing left in the registry, of an earlier launch either.
/// The same program running on other data keeps its helper, and loses Windows' help until it starts
/// again.
void polyvibe_crash_files_stop(const uint16_t *module);

#endif
