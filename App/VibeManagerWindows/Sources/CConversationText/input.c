#include "CConversationText.h"
#include <gtk/gtk.h>

// The keys and the files a field of the application takes for itself (#497): the new session's
// prompt, Open Quickly's field, the draft.

typedef struct {
  PolyvibeKeyHandler key;
  PolyvibeFilesHandler files;
  void *context;
  PolyvibeRelease release;
  gboolean composing;
} Input;

static void input_free(gpointer data, GClosure *closure) {
  Input *input = data;
  if (input->release) input->release(input->context);
  g_free(input);
}

// A key an input method is composing with is the input method's: Return accepts its text.
static void input_preedit(GtkWidget *widget, const char *text, Input *input) {
  input->composing = text && *text;
}

static gboolean input_key(GtkEventControllerKey *keys, guint key, guint code,
                          GdkModifierType modifiers, Input *input) {
  if (input->composing) return FALSE;
  return input->key(input->context, key,
                    modifiers & gtk_accelerator_get_default_mod_mask()) != 0;
}

void polyvibe_keys_connect(void *widget, int after_content, PolyvibeKeyHandler key, void *context,
                           PolyvibeRelease release) {
  Input *input = g_new0(Input, 1);
  input->key = key;
  input->context = context;
  input->release = release;
  GtkEventController *keys = gtk_event_controller_key_new();
  // Before the field: Return would be written in it, Escape would leave it.
  gtk_event_controller_set_propagation_phase(
      keys, after_content ? GTK_PHASE_BUBBLE : GTK_PHASE_CAPTURE);
  g_signal_connect_data(keys, "key-pressed", G_CALLBACK(input_key), input, input_free, 0);
  GtkWidget *text = GTK_WIDGET(widget);
  if (GTK_IS_EDITABLE(text)) {
    GtkEditable *delegate = gtk_editable_get_delegate(GTK_EDITABLE(text));
    if (delegate) text = GTK_WIDGET(delegate);
  }
  if (GTK_IS_TEXT_VIEW(text) || GTK_IS_TEXT(text))
    g_signal_connect(text, "preedit-changed", G_CALLBACK(input_preedit), input);
  gtk_widget_add_controller(GTK_WIDGET(widget), keys);
}

static gboolean input_drop(GtkDropTarget *target, const GValue *value, double x, double y,
                           Input *input) {
  if (!G_VALUE_HOLDS(value, GDK_TYPE_FILE_LIST)) return FALSE;
  GPtrArray *paths = g_ptr_array_new_with_free_func(g_free);
  for (GSList *it = gdk_file_list_get_files(g_value_get_boxed(value)); it; it = it->next) {
    char *path = g_file_get_path(it->data);
    if (path) g_ptr_array_add(paths, path);
  }
  gboolean accepted =
      paths->len > 0 &&
      input->files(input->context, (const char *const *)paths->pdata, paths->len, x, y) != 0;
  g_ptr_array_unref(paths);
  return accepted;
}

void polyvibe_files_connect(void *widget, PolyvibeFilesHandler files, void *context,
                            PolyvibeRelease release) {
  Input *input = g_new0(Input, 1);
  input->files = files;
  input->context = context;
  input->release = release;
  GtkDropTarget *target = gtk_drop_target_new(GDK_TYPE_FILE_LIST, GDK_ACTION_COPY);
  gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(target), GTK_PHASE_CAPTURE);
  g_signal_connect_data(target, "drop", G_CALLBACK(input_drop), input, input_free, 0);
  gtk_widget_add_controller(GTK_WIDGET(widget), GTK_EVENT_CONTROLLER(target));
}

// The pointer over a tab of the terminals' drawer (#820). Raw events, before the button: a gesture
// of ours would be cancelled as soon as the button claims the press.

typedef struct {
  PolyvibePointerHandler pointer;
  void *context;
  PolyvibeRelease release;
  guint32 last_time;
  double last_x;
  int presses;
} Pointer;

static void pointer_free(gpointer data, GClosure *closure) {
  Pointer *pointer = data;
  if (pointer->release) pointer->release(pointer->context);
  g_free(pointer);
}

static gboolean pointer_event(GtkEventControllerLegacy *controller, GdkEvent *event,
                              Pointer *pointer) {
  GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(controller));
  GdkEventType type = gdk_event_get_event_type(event);
  if (type == GDK_GRAB_BROKEN) {
    pointer->pointer(pointer->context, PolyvibePointerCancelled, 0);
    return FALSE;
  }
  gboolean is_button = type == GDK_BUTTON_PRESS || type == GDK_BUTTON_RELEASE;
  if (!is_button && type != GDK_MOTION_NOTIFY) return FALSE;
  if (is_button && gdk_button_event_get_button(event) != GDK_BUTTON_PRIMARY) return FALSE;
  GtkNative *native = gtk_widget_get_native(widget);
  double x, y, left, top;
  if (!native || !gdk_event_get_position(event, &x, &y)) return FALSE;
  gtk_native_get_surface_transform(native, &left, &top);
  x -= left;
  if (type == GDK_MOTION_NOTIFY) {
    // A press that drags is neither click of a double click.
    if (ABS(x - pointer->last_x) > 5) pointer->presses = 0;
    if (gdk_event_get_modifier_state(event) & GDK_BUTTON1_MASK)
      pointer->pointer(pointer->context, PolyvibePointerMoved, x);
    return FALSE;
  }
  if (type == GDK_BUTTON_PRESS) {
    int within = 400, distance = 5;
    g_object_get(gtk_widget_get_settings(widget), "gtk-double-click-time", &within,
                 "gtk-double-click-distance", &distance, NULL);
    guint32 time = gdk_event_get_time(event);
    gboolean follows = pointer->presses == 1 && time - pointer->last_time <= (guint32)within &&
                       ABS(x - pointer->last_x) <= distance;
    pointer->presses = follows ? 2 : 1;
    pointer->last_time = time;
    pointer->last_x = x;
    pointer->pointer(pointer->context, PolyvibePointerPressed, x);
    return FALSE;
  }
  pointer->pointer(pointer->context, PolyvibePointerReleased, x);
  if (pointer->presses == 2) {
    pointer->presses = 0;
    pointer->pointer(pointer->context, PolyvibePointerDoubleClicked, x);
  }
  return FALSE;
}

void polyvibe_pointer_connect(void *widget, PolyvibePointerHandler handler, void *context,
                              PolyvibeRelease release) {
  Pointer *pointer = g_new0(Pointer, 1);
  pointer->pointer = handler;
  pointer->context = context;
  pointer->release = release;
  GtkEventController *controller = gtk_event_controller_legacy_new();
  gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_CAPTURE);
  g_signal_connect_data(controller, "event", G_CALLBACK(pointer_event), pointer, pointer_free, 0);
  gtk_widget_add_controller(GTK_WIDGET(widget), controller);
}

// What the user does by hand in the window, whichever widget gets it (#960).

typedef struct {
  PolyvibeMovesHandler moved;
  void *context;
  PolyvibeRelease release;
} Moves;

static void moves_free(gpointer data, GClosure *closure) {
  Moves *moves = data;
  if (moves->release) moves->release(moves->context);
  g_free(moves);
}

// The letters typed do not move the keyboard, nor does a modifier alone.
static gboolean key_moves(GdkEvent *event) {
  if (gdk_key_event_is_modifier(event)) return FALSE;
  guint key = gdk_key_event_get_keyval(event);
  if (key == GDK_KEY_Tab || key == GDK_KEY_ISO_Left_Tab || key == GDK_KEY_KP_Tab) return TRUE;
  if (key >= GDK_KEY_Left && key <= GDK_KEY_Down) return TRUE;
  if (key >= GDK_KEY_KP_Left && key <= GDK_KEY_KP_Down) return TRUE;
  if (key >= GDK_KEY_F1 && key <= GDK_KEY_F35) return TRUE;
  GdkModifierType shortcut = GDK_CONTROL_MASK | GDK_ALT_MASK | GDK_SUPER_MASK;
  return (gdk_event_get_modifier_state(event) & shortcut) != 0;
}

static gboolean moves_event(GtkEventControllerLegacy *controller, GdkEvent *event, Moves *moves) {
  GdkEventType type = gdk_event_get_event_type(event);
  if (type == GDK_BUTTON_PRESS || type == GDK_TOUCH_BEGIN ||
      (type == GDK_KEY_PRESS && key_moves(event)))
    moves->moved(moves->context);
  return FALSE;
}

void polyvibe_moves_connect(void *window, PolyvibeMovesHandler moved, void *context,
                            PolyvibeRelease release) {
  Moves *moves = g_new0(Moves, 1);
  moves->moved = moved;
  moves->context = context;
  moves->release = release;
  GtkEventController *controller = gtk_event_controller_legacy_new();
  gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_CAPTURE);
  g_signal_connect_data(controller, "event", G_CALLBACK(moves_event), moves, moves_free, 0);
  gtk_widget_add_controller(GTK_WIDGET(window), controller);
}
