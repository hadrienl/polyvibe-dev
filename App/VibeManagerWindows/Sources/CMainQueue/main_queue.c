#include "CMainQueue.h"

#include <windows.h>

// Swift's main actor in WinUI's message loop (#497). swift-winui serves it from a timer, 50 ms
// after the last message and up to a second apart when nothing happens: each `await` that came back
// to it waited that long, with nothing running. libdispatch signals its main queue on an event that
// resets itself, for a run loop to wait on, as CoreFoundation's does: a thread of Windows' pool
// waits on it, and posts a message to a window that only receives messages.
extern void *_dispatch_get_main_queue_port_4CF(void);
extern void _dispatch_main_queue_callback_4CF(void *);

enum { serve_message = WM_APP + 1, resume_message = WM_APP + 2 };
enum { yield_milliseconds = 10, between_yields_milliseconds = 50 };

static HWND receiver;
static volatile LONG posted;
static PTP_TIMER resume;

static void drain(void) {
  static BOOL draining = FALSE;
  // From a loop run inside one of its own tasks, a dialog's: libdispatch signals again, once that
  // task ends, what is left in the queue.
  if (draining) return;
  draining = TRUE;
  _dispatch_main_queue_callback_4CF(NULL);
  draining = FALSE;
}

// Posted messages go before the keyboard and the mouse: tasks that call one another without end
// leave them a moment, now and then only, since an input may stay in the queue unread. The moment
// ends with a posted message: WM_TIMER waits for an empty queue, which WinUI does not leave while
// it renders.
static BOOL yields_to_input(void) {
  static ULONGLONG yielded;
  ULONGLONG now = GetTickCount64();
  LARGE_INTEGER due;
  FILETIME time;
  if (now - yielded < between_yields_milliseconds) return FALSE;
  if (HIWORD(GetQueueStatus(QS_INPUT)) == 0) return FALSE;
  yielded = now;
  due.QuadPart = -(LONGLONG)yield_milliseconds * 10000;
  time.dwLowDateTime = due.LowPart;
  time.dwHighDateTime = (DWORD)due.HighPart;
  SetThreadpoolTimer(resume, &time, 0, 0);
  return TRUE;
}

static LRESULT CALLBACK receive(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
  static BOOL yielding = FALSE;
  switch (message) {
    case serve_message:
      InterlockedExchange(&posted, 0);
      if (yielding) return 0;
      yielding = yields_to_input();
      if (!yielding) drain();
      return 0;
    case resume_message:
      yielding = FALSE;
      drain();
      return 0;
    default:
      return DefWindowProcW(window, message, wParam, lParam);
  }
}

static VOID CALLBACK resumed(PTP_CALLBACK_INSTANCE instance, PVOID context, PTP_TIMER timer) {
  (void)instance;
  (void)context;
  // Refused when the thread's queue is full: again, or the tasks would wait for ever.
  while (!PostMessageW(receiver, resume_message, 0, 0) && IsWindow(receiver)) Sleep(1);
  (void)timer;
}

static VOID CALLBACK signaled(PVOID context, BOOLEAN timedOut) {
  (void)context;
  (void)timedOut;
  if (InterlockedExchange(&posted, 1) != 0) return;
  // The signal is consumed: a message refused, the queue full, is posted again.
  while (!PostMessageW(receiver, serve_message, 0, 0) && IsWindow(receiver)) Sleep(1);
}

int polyvibe_main_queue_serve(void) {
  static const wchar_t name[] = L"PolyvibeMainQueue";
  HANDLE wait = NULL;
  WNDCLASSEXW description = {0};
  if (receiver != NULL) return 1;
  if (resume == NULL) resume = CreateThreadpoolTimer(resumed, NULL, NULL);
  if (resume == NULL) return 0;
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
