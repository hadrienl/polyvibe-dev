#include "CWinSparkle.h"

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <stdlib.h>
#include <time.h>
#include <wchar.h>
#include <windows.h>

// WinSparkle 0.9.4's functions, as its winsparkle.h declares them (__cdecl, the only convention of
// x64). Each is looked for by name: one missing is another library's.
static struct {
  void (*init)(void);
  void (*set_appcast_url)(const char *);
  int (*set_eddsa_public_key)(const char *);
  void (*set_app_details)(const wchar_t *, const wchar_t *, const wchar_t *);
  void (*set_app_build_version)(const wchar_t *);
  void (*set_registry_path)(const char *);
  void (*set_lang)(const char *);
  void (*set_automatic_check_for_updates)(int);
  void (*set_update_check_interval)(int);
  time_t (*get_last_check_time)(void);
  void (*set_error_callback)(void (*)(void));
  void (*set_update_dismissed_callback)(void (*)(void));
  void (*set_did_not_find_update_callback)(void (*)(void));
  void (*set_user_run_installer_callback)(int (*)(const wchar_t *));
  void (*check_update_with_ui)(void);
} sparkle;

static PolyvibeSparkleHandler sparkle_handler;
static int sparkle_started;

static void sparkle_ended(void) { sparkle_handler(PolyvibeSparkleEnded, NULL); }
static void sparkle_failed(void) { sparkle_handler(PolyvibeSparkleFailed, NULL); }

// 1: handled. WinSparkle closes its window and starts nothing: the application asks about the agents
// first, then starts the installer as the last thing it does.
static int sparkle_installer(const wchar_t *path) {
  sparkle_handler(PolyvibeSparkleInstaller, (const uint16_t *)path);
  return 1;
}

static int sparkle_load(const wchar_t *library) {
  // From its whole path, its own libraries from Windows' folder alone: never one that somebody put in
  // the working folder or on the PATH.
  HMODULE module = LoadLibraryExW(library, NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!module) return 0;
  const struct {
    const char *name;
    void **function;
  } functions[] = {
      {"win_sparkle_init", (void **)&sparkle.init},
      {"win_sparkle_set_appcast_url", (void **)&sparkle.set_appcast_url},
      {"win_sparkle_set_eddsa_public_key", (void **)&sparkle.set_eddsa_public_key},
      {"win_sparkle_set_app_details", (void **)&sparkle.set_app_details},
      {"win_sparkle_set_app_build_version", (void **)&sparkle.set_app_build_version},
      {"win_sparkle_set_registry_path", (void **)&sparkle.set_registry_path},
      {"win_sparkle_set_lang", (void **)&sparkle.set_lang},
      {"win_sparkle_set_automatic_check_for_updates",
       (void **)&sparkle.set_automatic_check_for_updates},
      {"win_sparkle_set_update_check_interval", (void **)&sparkle.set_update_check_interval},
      {"win_sparkle_get_last_check_time", (void **)&sparkle.get_last_check_time},
      {"win_sparkle_set_error_callback", (void **)&sparkle.set_error_callback},
      {"win_sparkle_set_update_dismissed_callback",
       (void **)&sparkle.set_update_dismissed_callback},
      {"win_sparkle_set_did_not_find_update_callback",
       (void **)&sparkle.set_did_not_find_update_callback},
      {"win_sparkle_set_user_run_installer_callback",
       (void **)&sparkle.set_user_run_installer_callback},
      {"win_sparkle_check_update_with_ui", (void **)&sparkle.check_update_with_ui},
  };
  for (size_t index = 0; index < sizeof functions / sizeof *functions; index++) {
    *functions[index].function = (void *)GetProcAddress(module, functions[index].name);
    if (!*functions[index].function) return 0;
  }
  return 1;
}

int polyvibe_sparkle_start(const uint16_t *library, const char *feed, const char *public_key,
                           const uint16_t *version, const uint16_t *build,
                           const char *registry_path, const char *language, int checks,
                           int interval, PolyvibeSparkleHandler handler) {
  if (sparkle_started || !handler || !sparkle_load((const wchar_t *)library)) return 0;
  // Refused, there is no going on: without a key WinSparkle would take an update nobody signed.
  if (!sparkle.set_eddsa_public_key(public_key)) return 0;
  sparkle_handler = handler;
  sparkle.set_app_details(L"Hadrien Lanneau", L"Polyvibe", (const wchar_t *)version);
  sparkle.set_app_build_version((const wchar_t *)build);
  sparkle.set_registry_path(registry_path);
  sparkle.set_lang(language);
  sparkle.set_appcast_url(feed);
  // Said before it starts, or it would ask for itself at the second launch.
  sparkle.set_automatic_check_for_updates(checks);
  sparkle.set_update_check_interval(interval);
  sparkle.set_error_callback(sparkle_failed);
  sparkle.set_update_dismissed_callback(sparkle_ended);
  sparkle.set_did_not_find_update_callback(sparkle_ended);
  sparkle.set_user_run_installer_callback(sparkle_installer);
  sparkle.init();
  sparkle_started = 1;
  return 1;
}

void polyvibe_sparkle_set_feed(const char *feed) {
  if (sparkle_started) sparkle.set_appcast_url(feed);
}

void polyvibe_sparkle_set_checks(int automatically, int interval) {
  if (!sparkle_started) return;
  sparkle.set_automatic_check_for_updates(automatically);
  sparkle.set_update_check_interval(interval);
}

int64_t polyvibe_sparkle_last_check(void) {
  return sparkle_started ? (int64_t)sparkle.get_last_check_time() : -1;
}

void polyvibe_sparkle_check(void) {
  if (sparkle_started) sparkle.check_update_with_ui();
}

int polyvibe_program_text(const uint16_t *path, const uint16_t *name, uint16_t *text,
                          int capacity) {
  DWORD ignored = 0;
  DWORD size = GetFileVersionInfoSizeW((const wchar_t *)path, &ignored);
  if (!size || capacity < 1) return 0;
  void *information = malloc(size);
  if (!information) return 0;
  int found = 0;
  if (GetFileVersionInfoW((const wchar_t *)path, 0, size, information)) {
    // The first language the resource declares: an installer has one.
    struct {
      WORD language, page;
    } *translation = NULL;
    UINT length = 0;
    wchar_t key[128];
    wchar_t *value = NULL;
    if (VerQueryValueW(information, L"\\VarFileInfo\\Translation", (void **)&translation,
                       &length) &&
        length >= sizeof *translation &&
        swprintf(key, 128, L"\\StringFileInfo\\%04x%04x\\%ls", translation->language,
                 translation->page, (const wchar_t *)name) > 0 &&
        VerQueryValueW(information, key, (void **)&value, &length) && length > 0 &&
        wcslen(value) < (size_t)capacity) {
      wcscpy((wchar_t *)text, value);
      found = 1;
    }
  }
  free(information);
  return found;
}

int polyvibe_program_run(const uint16_t *path, const uint16_t *command_line) {
  // CreateProcessW writes in the command line it is given.
  wchar_t *line = _wcsdup((const wchar_t *)command_line);
  if (!line) return 0;
  STARTUPINFOW startup = {.cb = sizeof startup};
  PROCESS_INFORMATION process = {0};
  // Out of a job this process may be in, which would stop the installer with it, where the job allows.
  BOOL started = CreateProcessW((const wchar_t *)path, line, NULL, NULL, FALSE,
                                CREATE_BREAKAWAY_FROM_JOB, NULL, NULL, &startup, &process);
  if (!started && GetLastError() == ERROR_ACCESS_DENIED) {
    wcscpy(line, (const wchar_t *)command_line);
    started = CreateProcessW((const wchar_t *)path, line, NULL, NULL, FALSE, 0, NULL, NULL,
                             &startup, &process);
  }
  free(line);
  if (!started) return 0;
  CloseHandle(process.hThread);
  CloseHandle(process.hProcess);
  return 1;
}
#endif
