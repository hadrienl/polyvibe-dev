#include "CMainQueue.h"

#include <windows.h>

// Swift's main actor in WinUI's message loop (#497). swift-winui serves it from a timer, 50 ms
// after the last message and up to a second apart when nothing happens: each `await` that came back
// to it waited that long, with nothing running. libdispatch signals its main queue on an event that
// resets itself, for a run loop to wait on, as CoreFoundation's does: a thread of Windows' pool
// waits on it, and posts a message to a window that only receives messages.
extern void *_dispatch_get_main_queue_port_4CF(void);
extern void _dispatch_main_queue_callback_4CF(void *);

enum { serve_message = WM_APP + 1, retry_timer = 1 };

static HWND receiver;
static volatile LONG posted;

static void drain(void) {
  static BOOL draining = FALSE;
  // From a loop run inside one of its own tasks, a dialog's: libdispatch signals again, once that
  // task ends, what is left in the queue.
  if (draining) return;
  draining = TRUE;
  _dispatch_main_queue_callback_4CF(NULL);
  draining = FALSE;
}

static LRESULT CALLBACK receive(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
  switch (message) {
    case serve_message:
      InterlockedExchange(&posted, 0);
      // Posted messages go before the keyboard and the mouse, timers after: what the user does is
      // never kept waiting by tasks that call one another.
      if (HIWORD(GetQueueStatus(QS_INPUT)) != 0 &&
          SetTimer(window, retry_timer, USER_TIMER_MINIMUM, NULL) != 0) {
        return 0;
      }
      drain();
      return 0;
    case WM_TIMER:
      KillTimer(window, retry_timer);
      drain();
      return 0;
    default:
      return DefWindowProcW(window, message, wParam, lParam);
  }
}

static VOID CALLBACK signaled(PVOID context, BOOLEAN timedOut) {
  (void)context;
  (void)timedOut;
  if (InterlockedExchange(&posted, 1) == 0 && !PostMessageW(receiver, serve_message, 0, 0)) {
    InterlockedExchange(&posted, 0);
  }
}

int polyvibe_main_queue_serve(void) {
  static const wchar_t name[] = L"PolyvibeMainQueue";
  HANDLE wait = NULL;
  WNDCLASSEXW description = {0};
  if (receiver != NULL) return 1;
  description.cbSize = sizeof description;
  description.lpfnWndProc = receive;
  description.hInstance = GetModuleHandleW(NULL);
  description.lpszClassName = name;
  if (RegisterClassExW(&description) == 0) return 0;
  receiver = CreateWindowExW(0, name, name, 0, 0, 0, 0, 0, HWND_MESSAGE, NULL,
                             description.hInstance, NULL);
  if (receiver == NULL) return 0;
  if (!RegisterWaitForSingleObject(&wait, _dispatch_get_main_queue_port_4CF(), signaled, NULL,
                                   INFINITE, WT_EXECUTEINWAITTHREAD)) {
    DestroyWindow(receiver);
    receiver = NULL;
    return 0;
  }
  return 1;
}
