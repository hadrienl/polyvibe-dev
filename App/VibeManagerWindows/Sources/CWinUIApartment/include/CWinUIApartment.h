// The COM apartment WinUI runs in (#756). swift-winui 0.2.2's `SwiftApplication.main()` starts the
// Windows Runtime in the multi-threaded apartment (`RoInitialize(RO_INIT_MULTITHREADED)`), where
// UI Automation calls XAML from its own threads and kills the window (moreSwift/swift-cross-ui#787).
// WinUI expects the single-threaded apartment, as every XAML application starts in. The
// application can neither call that `main()` with another apartment (WinUIBackend calls it) nor
// set the apartment first (its `RoInitialize` would fail with `RPC_E_CHANGED_MODE`, which it turns
// into `fatalError`). What it can do is answer that one call itself: the import slot of
// `RoInitialize` in the executable's own import table — swift-winui is linked into it — is pointed
// at a function that asks for the single-threaded apartment instead, on the main thread only.
#ifndef C_WINUI_APARTMENT_H
#define C_WINUI_APARTMENT_H

#include <stdint.h>

/// What the redirection did, for the measures.
typedef struct {
  /// 1 when the single-threaded apartment was asked for.
  int32_t requested;
  /// Import slots of `RoInitialize` pointed at the redirection (0: none found, nothing changed).
  int32_t patchedSlots;
  /// `RoInitialize` calls seen on the main thread since.
  int32_t mainThreadCalls;
  /// The first one's request: 0 single-threaded, 1 multi-threaded, -1 none yet.
  int32_t firstRequest;
  /// The `HRESULT` of the single-threaded `RoInitialize` made in its place, 0 if none was made.
  int32_t singleThreadedResult;
  /// 1 when that failed with `RPC_E_CHANGED_MODE` (the thread already in the multi-threaded
  /// apartment) and the original request was made instead, as without the redirection.
  int32_t fellBack;
  /// The `HRESULT` returned to the caller.
  int32_t returnedResult;
} PolyvibeApartmentHook;

/// Points the executable's import slots of `RoInitialize` at the redirection, from the main
/// thread, before WinUI starts. Returns the number of slots changed.
int32_t polyvibe_apartment_redirect_ro_initialize(void);

/// What the redirection has done so far.
PolyvibeApartmentHook polyvibe_apartment_hook_report(void);

/// Whether this process is the first of the user's session to hold the named mutex `name`
/// (UTF-16, NUL-terminated), which it then keeps until it ends. A second instance only hands its
/// activation to the first and quits; WinUIBackend waits for that on the main thread, a wait seen
/// never to end in the single-threaded apartment (its completion, presumably, is sent back to the
/// blocked thread), so a second instance stays in the multi-threaded one, where it ends.
int32_t polyvibe_apartment_first_instance(const uint16_t *name);

/// `CoGetApartmentType` for the calling thread: its `HRESULT`, the type and its qualifier.
int32_t polyvibe_apartment_current(int32_t *type, int32_t *qualifier);

#endif
