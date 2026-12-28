#include "CConversationText.h"
#include <gtk/gtk.h>
#ifdef GDK_WINDOWING_X11
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <gdk/x11/gdkx.h>
#endif

// The floating panel of #497, and whether the application is in front, which says when it shows.

static const char *PANEL = "polyvibe-panel";
#ifdef GDK_WINDOWING_X11
static const char *PLACE = "polyvibe-panel-place";
#endif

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

typedef struct {
  int x, y;
} Place;

// From the surface's corner to the window's far edges: GTK draws the bar, and a shadow around it
// which is not to be counted.
static void x11_extent(gpointer window, GdkSurface *surface, int *width, int *height) {
  double left = 0, top = 0;
  int wide = gtk_widget_get_width(GTK_WIDGET(window));
  int high = gtk_widget_get_height(GTK_WIDGET(window));
  gtk_native_get_surface_transform(GTK_NATIVE(window), &left, &top);
  if (width) *width = wide > 0 ? (int)left + wide : gdk_surface_get_width(surface);
  if (height) *height = high > 0 ? (int)top + high : gdk_surface_get_height(surface);
}

// Where it is on the root window, kept as it hides: a window manager places a window anew each time
// it is mapped.
static void x11_keep_place(void *window) {
  GdkSurface *surface = x11_surface(window);
  if (!surface || !gtk_widget_get_mapped(GTK_WIDGET(window))) return;
  Display *display = gdk_x11_display_get_xdisplay(gdk_surface_get_display(surface));
  Place *place = g_new0(Place, 1);
  Window child;
  XTranslateCoordinates(display, gdk_x11_surface_get_xid(surface), DefaultRootWindow(display), 0,
                        0, &place->x, &place->y, &child);
  g_object_set_data_full(G_OBJECT(window), PLACE, place, g_free);
}

// Asks the window manager to move it, in the root window's pixels.
static void x11_move(GdkSurface *surface, Place place) {
  Display *display = gdk_x11_display_get_xdisplay(gdk_surface_get_display(surface));
  XEvent event = {0};
  event.xclient.type = ClientMessage;
  event.xclient.window = gdk_x11_surface_get_xid(surface);
  event.xclient.message_type = XInternAtom(display, "_NET_MOVERESIZE_WINDOW", False);
  event.xclient.format = 32;
  // The window's own corner, its frame left out; x and y given; from an application.
  event.xclient.data.l[0] = StaticGravity | 1 << 8 | 1 << 9 | 1 << 12;
  event.xclient.data.l[1] = place.x;
  event.xclient.data.l[2] = place.y;
  XSendEvent(display, DefaultRootWindow(display), False,
             SubstructureRedirectMask | SubstructureNotifyMask, &event);
}

// A longer request makes it taller, downwards: too near the bottom of the screen, it goes up.
static gboolean x11_keep_inside(gpointer window) {
  GdkSurface *surface = x11_surface(window);
  if (surface && gtk_widget_get_mapped(GTK_WIDGET(window))) {
    GdkDisplay *gdk = gdk_surface_get_display(surface);
    GdkMonitor *monitor = gdk_display_get_monitor_at_surface(gdk, surface);
    if (monitor) {
      Display *display = gdk_x11_display_get_xdisplay(gdk);
      Place place;
      Window child;
      XTranslateCoordinates(display, gdk_x11_surface_get_xid(surface), DefaultRootWindow(display),
                            0, 0, &place.x, &place.y, &child);
      GdkRectangle area;
      gdk_x11_monitor_get_workarea(monitor, &area);
      int scale = gdk_surface_get_scale_factor(surface);
      int height;
      x11_extent(window, surface, NULL, &height);
      int lowest = (area.y + area.height - height) * scale;
      if (place.y > lowest - 24 * scale) {
        place.y = MAX(lowest - 24 * scale, area.y * scale);
        x11_move(surface, place);
        XFlush(display);
      }
    }
  }
  g_object_unref(window);
  return G_SOURCE_REMOVE;
}

static void x11_height_changed(GdkSurface *surface, GParamSpec *spec, gpointer window) {
  (void)surface;
  (void)spec;
  g_idle_add(x11_keep_inside, g_object_ref(window));
}

// Whole above the bottom of the screen it was left on: what it says now can be longer.
static void x11_lift(void *window, GdkSurface *surface, Place *place) {
  GListModel *monitors = gdk_display_get_monitors(gdk_surface_get_display(surface));
  int scale = gdk_surface_get_scale_factor(surface);
  double left = 0, top = 0;
  gtk_native_get_surface_transform(GTK_NATIVE(window), &left, &top);
  for (guint i = 0; i < g_list_model_get_n_items(monitors); i++) {
    GdkMonitor *monitor = g_list_model_get_item(monitors, i);
    GdkRectangle area;
    gdk_monitor_get_geometry(monitor, &area);
    // The window's own corner: the shadow's can be on the next screen.
    int isThere = gdk_rectangle_contains_point(&area, place->x / scale + (int)left,
                                               place->y / scale + (int)top);
    gdk_x11_monitor_get_workarea(monitor, &area);
    g_object_unref(monitor);
    if (!isThere) continue;
    int height;
    x11_extent(window, surface, NULL, &height);
    int lowest = (area.y + area.height - height) * scale;
    if (place->y > lowest) place->y = MAX(lowest - 24 * scale, area.y * scale);
    return;
  }
}

// Where it was, or at first the bottom right of the main screen's work area.
static void x11_place(void *window, GdkSurface *surface) {
  GdkDisplay *gdk = gdk_surface_get_display(surface);
  Place *kept = g_object_get_data(G_OBJECT(window), PLACE);
  Place place = {0, 0};
  if (kept) {
    place = *kept;
    x11_lift(window, surface, &place);
  } else {
    GdkMonitor *monitor = gdk_x11_display_get_primary_monitor(gdk);
    if (!monitor) return;
    GdkRectangle area;
    gdk_x11_monitor_get_workarea(monitor, &area);
    int scale = gdk_surface_get_scale_factor(surface);
    int width, height;
    x11_extent(window, surface, &width, &height);
    place.x = (area.x + area.width - width - 24) * scale;
    place.y = (area.y + area.height - height - 24) * scale;
  }
  x11_move(surface, place);
}

// Once it is mapped: GDK writes the state itself as it maps, so the window manager is asked.
static gboolean x11_after_map(gpointer window) {
  GdkSurface *surface = x11_surface(window);
  if (surface && gtk_widget_get_mapped(GTK_WIDGET(window))) {
    x11_add_state(surface, "_NET_WM_STATE_ABOVE", "_NET_WM_STATE_STICKY");
    x11_add_state(surface, "_NET_WM_STATE_SKIP_TASKBAR", "_NET_WM_STATE_SKIP_PAGER");
    g_signal_handlers_disconnect_by_func(surface, x11_height_changed, window);
    g_signal_connect_object(surface, "notify::height", G_CALLBACK(x11_height_changed), window, 0);
    x11_place(window, surface);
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

void polyvibe_panel_hide(void *window) {
#ifdef GDK_WINDOWING_X11
  x11_keep_place(window);
#endif
  gtk_widget_set_visible(GTK_WIDGET(window), FALSE);
}
