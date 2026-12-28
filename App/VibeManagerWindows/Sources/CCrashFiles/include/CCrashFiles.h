// The small file kept when Polyvibe stops dead (#905), while the detailed log is on. It is never
// written by the process that is falling, but by one of two others (CrashHelper/crash_helper.c):
// - `PolyvibeCrash.exe`, started with the setting, which waits. The application's last filter tells
//   it, and waits for it to be done;
// - `PolyvibeCrash.dll`, which Windows Error Reporting loads in WerFault.exe, for the ends that reach
//   no filter (a fail-fast, a stack that is full). Windows does not take every crash: it comes second.
// This part, in the application, says where to write and calls them.
#ifndef C_CRASH_FILES_H
#define C_CRASH_FILES_H

#include <stdbool.h>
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

/// From now on, a crash leaves a file in `folder`. `module` is the full path of the .dll, the .exe
/// being beside it. False when neither can be had.
bool polyvibe_crash_files_start(const uint16_t *module, const uint16_t *folder);
/// No file from now on, no helper, and nothing left in the registry. Does nothing when nothing was
/// started: the registry's entry may be that of another copy, on data of its own.
void polyvibe_crash_files_stop(void);

#endif
