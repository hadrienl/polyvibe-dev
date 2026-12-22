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
