#include "CConversationText.h"
#include <gtk/gtk.h>
#ifdef GDK_WINDOWING_X11
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <gdk/x11/gdkx.h>
#endif

// The floating panel of #497, and whether the application is in front, which says when it shows.

static const char *PANEL = "polyvibe-panel";

typedef struct {
  PolyvibeActivity changed;
  void *context;
  int active;
  guint pending;
} Activity;

static Activity activity = {.active = -1};

static gboolean activity_read(gpointer data) {
  activity.pending = 0;
  int active = 0;
  GListModel *windows = gtk_window_get_toplevels();
  for (guint i = 0; i < g_list_model_get_n_items(windows); i++) {
    GtkWindow *window = g_list_model_get_item(windows, i);
    if (!g_object_get_data(G_OBJECT(window), PANEL) && gtk_window_is_active(window)) active = 1;
    g_object_unref(window);
  }
  if (active != activity.active) {
    activity.active = active;
    activity.changed(activity.context, active);
  }
  return G_SOURCE_REMOVE;
}

// Going from one window of the application to another, none has the keyboard for a moment.
static void activity_changed(void) {
  if (!activity.pending) activity.pending = g_timeout_add(150, activity_read, NULL);
}

static void activity_follow(GListModel *windows, guint position, guint removed, guint added,
                            gpointer data) {
  for (guint i = position; i < position + added; i++) {
    GtkWindow *window = g_list_model_get_item(windows, i);
    g_signal_connect(window, "notify::is-active", G_CALLBACK(activity_changed), NULL);
    g_object_unref(window);
  }
  activity_changed();
}

void polyvibe_activity_observe(PolyvibeActivity changed, void *context) {
  if (activity.changed) return;
  activity.changed = changed;
  activity.context = context;
  GListModel *windows = gtk_window_get_toplevels();
  g_signal_connect(windows, "items-changed", G_CALLBACK(activity_follow), NULL);
  activity_follow(windows, 0, 0, g_list_model_get_n_items(windows), NULL);
}

#ifdef GDK_WINDOWING_X11
G_GNUC_BEGIN_IGNORE_DEPRECATIONS
static GdkSurface *x11_surface(void *window) {
  GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(window));
  return surface && GDK_IS_X11_SURFACE(surface) ? surface : NULL;
}

// Before it is mapped: a utility window, whose user time of 0 says that nobody asked for it, so
// that the window manager leaves the keyboard where it is (EWMH, _NET_WM_USER_TIME).
static void x11_before_map(void *window) {
  GdkSurface *surface = x11_surface(window);
  if (!surface) return;
  Display *display = gdk_x11_display_get_xdisplay(gdk_surface_get_display(surface));
  Atom utility = XInternAtom(display, "_NET_WM_WINDOW_TYPE_UTILITY", False);
  XChangeProperty(display, gdk_x11_surface_get_xid(surface),
                  XInternAtom(display, "_NET_WM_WINDOW_TYPE", False), XA_ATOM, 32, PropModeReplace,
                  (unsigned char *)&utility, 1);
  gdk_x11_surface_set_user_time(surface, 0);
}

static void x11_add_state(GdkSurface *surface, const char *first, const char *second) {
  Display *display = gdk_x11_display_get_xdisplay(gdk_surface_get_display(surface));
  XEvent event = {0};
  event.xclient.type = ClientMessage;
  event.xclient.window = gdk_x11_surface_get_xid(surface);
  event.xclient.message_type = XInternAtom(display, "_NET_WM_STATE", False);
  event.xclient.format = 32;
  event.xclient.data.l[0] = 1;  // _NET_WM_STATE_ADD
  event.xclient.data.l[1] = (long)XInternAtom(display, first, False);
  event.xclient.data.l[2] = (long)XInternAtom(display, second, False);
  event.xclient.data.l[3] = 1;  // from an application
  XSendEvent(display, DefaultRootWindow(display), False,
             SubstructureRedirectMask | SubstructureNotifyMask, &event);
}

// Once it is mapped: GDK writes the state itself as it maps, so the window manager is asked.
static gboolean x11_after_map(gpointer window) {
  GdkSurface *surface = x11_surface(window);
  if (surface && gtk_widget_get_mapped(GTK_WIDGET(window))) {
    x11_add_state(surface, "_NET_WM_STATE_ABOVE", "_NET_WM_STATE_STICKY");
    x11_add_state(surface, "_NET_WM_STATE_SKIP_TASKBAR", "_NET_WM_STATE_SKIP_PAGER");
    XFlush(gdk_x11_display_get_xdisplay(gdk_surface_get_display(surface)));
  }
  g_object_unref(window);
  return G_SOURCE_REMOVE;
}
G_GNUC_END_IGNORE_DEPRECATIONS
#endif

int polyvibe_panel_prepare(void *window) {
  g_object_set_data(G_OBJECT(window), PANEL, GINT_TO_POINTER(1));
#ifdef GDK_WINDOWING_X11
  G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  if (GDK_IS_X11_DISPLAY(gtk_widget_get_display(GTK_WIDGET(window)))) return 1;
  G_GNUC_END_IGNORE_DEPRECATIONS
#endif
  return 0;
}

void polyvibe_panel_show(void *window) {
  GtkWidget *widget = GTK_WIDGET(window);
  if (gtk_widget_get_visible(widget)) return;
#ifdef GDK_WINDOWING_X11
  gtk_widget_realize(widget);
  x11_before_map(window);
#endif
  // Not `gtk_window_present`, which asks for the keyboard.
  gtk_widget_set_visible(widget, TRUE);
#ifdef GDK_WINDOWING_X11
  g_timeout_add(50, x11_after_map, g_object_ref(window));
#endif
}
