#include "CConversationText.h"

#include <gtk/gtk.h>

// GTK's tooltips, while the pointer is over a window of Polyvibe only (#928). Up to 4.20 at least,
// GTK drops the display's tooltip half a second after hiding it, and makes another at the next
// event, starting its delay whatever the event is: the pointer leaving the window too. The tooltip
// then opened over the application in front, and stayed; the pointer coming to another window of
// Polyvibe moved it there, placed off the screen: `gdk_monitor_get_geometry: assertion
// 'GDK_IS_MONITOR (monitor)' failed`.
//
// The display is asked: refusing the widgets without GTK's "prelight" left half of these tooltips
// on the CI, after a menu closed by another session.
static gboolean pointer_is_over_us(GtkWidget *widget) {
  GdkSeat *seat = gdk_display_get_default_seat(gtk_widget_get_display(widget));
  GdkDevice *pointer = seat ? gdk_seat_get_pointer(seat) : NULL;
  return !pointer || gdk_device_get_surface_at_position(pointer, NULL, NULL) != NULL;
}

static gboolean query_tooltip(GtkWidget *widget, int x, int y, gboolean keyboard,
                              GtkTooltip *tooltip) {
  gboolean shown = FALSE;
  if (!keyboard && !pointer_is_over_us(widget)) return FALSE;
  g_signal_chain_from_overridden_handler(widget, x, y, keyboard, tooltip, &shown);
  return shown;
}

void polyvibe_tooltips_follow_pointer(void) {
  static gboolean done = FALSE;
  if (done) return;
  done = TRUE;
  // `GtkWidget`'s own handler cannot be overridden, its subclasses' can: those given a tooltip,
  // SwiftCrossUI's `help` being a `GtkFixed`.
  GType types[] = {GTK_TYPE_FIXED, GTK_TYPE_BUTTON, GTK_TYPE_MENU_BUTTON, GTK_TYPE_ENTRY,
                   GTK_TYPE_LABEL, GTK_TYPE_BOX,    GTK_TYPE_IMAGE,       GTK_TYPE_TEXT_VIEW};
  for (size_t index = 0; index < G_N_ELEMENTS(types); index++) {
    gpointer class = g_type_class_ref(types[index]);
    g_signal_override_class_handler("query-tooltip", types[index], G_CALLBACK(query_tooltip));
    g_type_class_unref(class);
  }
}
