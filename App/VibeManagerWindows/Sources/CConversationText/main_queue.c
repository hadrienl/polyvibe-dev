#include "CConversationText.h"

#include <glib-unix.h>
#include <stdint.h>
#include <unistd.h>

// Swift's main actor on GTK's main loop (#497). GtkBackend serves it every 50 ms at most: each
// `await` that came back to it waited that long, with nothing running. libdispatch signals its main
// queue on a descriptor, for a run loop to wait on, as CoreFoundation's does.
extern int _dispatch_get_main_queue_handle_4CF(void);
extern void _dispatch_main_queue_callback_4CF(void *);

static gboolean serve(gint descriptor, GIOCondition condition, gpointer data) {
  static gboolean serving = FALSE;
  uint64_t count;
  (void)condition;
  (void)data;
  // The descriptor does not block: read until empty, or the loop would wake without end.
  while (read(descriptor, &count, sizeof count) > 0) {
  }
  // From a loop run inside one of its own tasks: the queue goes on once that task ends.
  if (serving) return G_SOURCE_CONTINUE;
  serving = TRUE;
  _dispatch_main_queue_callback_4CF(NULL);
  serving = FALSE;
  return G_SOURCE_CONTINUE;
}

void polyvibe_main_queue_serve(void) {
  static gboolean served = FALSE;
  if (served) return;
  served = TRUE;
  g_unix_fd_add(_dispatch_get_main_queue_handle_4CF(), G_IO_IN, serve, NULL);
}
