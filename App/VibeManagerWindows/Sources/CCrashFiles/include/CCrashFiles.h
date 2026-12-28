// The small file kept when Polyvibe stops dead (#905), while the detailed log is on. It is written
// by `PolyvibeCrash.dll` (CrashHelper/crash_helper.c), which Windows Error Reporting loads in a
// process of its own, WerFault.exe: nothing is asked of the process that is falling. This part, in
// the application, only says where to write, and asks Windows to call the other.
#ifndef C_CRASH_FILES_H
#define C_CRASH_FILES_H

#include <stdbool.h>
#include <stdint.h>

#define POLYVIBE_CRASH_MAGIC 0x48435650u  // "PVCH"
#define POLYVIBE_CRASH_FOLDER_LENGTH 1024

/// What the helper reads in the memory of the process that stopped.
typedef struct {
  uint32_t magic;
  /// The structure's own size: a helper of another version reads nothing.
  uint32_t size;
  uint32_t is_on;
  uint16_t folder[POLYVIBE_CRASH_FOLDER_LENGTH];
} PolyvibeCrashContext;

/// From now on, a crash leaves a file in `folder`. `module` is the full path of the helper. False
/// when Windows refuses it.
bool polyvibe_crash_files_start(const uint16_t *module, const uint16_t *folder);
/// No file from now on, and nothing left in the registry. Does nothing when nothing was started: the
/// registry's entry may be that of another copy, on data of its own.
void polyvibe_crash_files_stop(void);

#endif
