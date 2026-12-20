#include "CConversationText.h"
#include <gtk/gtk.h>

typedef struct {
  ComposerKey key;
  ComposerFile file;
  ComposerPasteStart start;
  ComposerPasteEnd end;
  ComposerInsertion insertion;
  gboolean composing;
} Composer;

static void preedit(GtkTextView *view, const char *text, Composer *composer) {
  composer->composing = text && *text;
}

static gboolean key_pressed(GtkEventControllerKey *keys, guint key, guint code,
                            GdkModifierType modifiers, Composer *composer) {
  if (composer->composing || (modifiers & gtk_accelerator_get_default_mod_mask())) return FALSE;
  return composer->key(key);
}

static gboolean drop(GtkDropTarget *target, const GValue *value, double x, double y,
                     Composer *composer) {
  if (!G_VALUE_HOLDS(value, GDK_TYPE_FILE_LIST)) return FALSE;
  gboolean accepted = FALSE;
  for (GSList *it = gdk_file_list_get_files(g_value_get_boxed(value)); it; it = it->next) {
    char *path = g_file_get_path(it->data);
    if (path) {
      composer->file(path);
      accepted = TRUE;
      g_free(path);
    }
  }
  return accepted;
}

typedef struct {
  ComposerPasteEnd end;
  void *session;
} Paste;

static void texture_ready(GObject *source, GAsyncResult *result, gpointer data) {
  Paste *paste = data;
  GdkTexture *texture = gdk_clipboard_read_texture_finish(GDK_CLIPBOARD(source), result, NULL);
  GBytes *png = texture ? gdk_texture_save_to_png_bytes(texture) : NULL;
  gsize length = 0;
  const guint8 *bytes = png ? g_bytes_get_data(png, &length) : NULL;
  paste->end(paste->session, bytes, length);
  g_clear_pointer(&png, g_bytes_unref);
  g_clear_object(&texture);
  g_free(paste);
}

static void paste_clipboard(GtkTextView *view, Composer *composer) {
  GdkClipboard *clipboard = gtk_widget_get_clipboard(GTK_WIDGET(view));
  if (!gdk_content_formats_contain_gtype(gdk_clipboard_get_formats(clipboard), GDK_TYPE_TEXTURE))
    return;
  void *session = composer->start();
  if (!session) return;
  g_signal_stop_emission_by_name(view, "paste-clipboard");
  Paste *paste = g_new(Paste, 1);
  paste->session = session;
  paste->end = composer->end;
  gdk_clipboard_read_texture_async(clipboard, NULL, texture_ready, paste);
}

// Before the buffer changes, so a bulk insertion need not be laid out by GTK.
static void insert_text_for_view(GtkTextBuffer *buffer, GtkTextIter *iter, const char *text, int length,
                        GtkWidget *view) {
  Composer *composer = g_object_get_data(G_OBJECT(view), "polyvibe-composer");
  if (length <= 1) return;
  char *copy = g_strndup(text, length);
  if (!composer->insertion(copy)) g_signal_stop_emission_by_name(buffer, "insert-text");
  g_free(copy);
}

void polyvibe_composer_connect(void *widget, ComposerKey key, ComposerFile file,
                               ComposerPasteStart start, ComposerPasteEnd end, ComposerInsertion insertion) {
  GtkWidget *view = GTK_WIDGET(widget);
  if (!GTK_IS_TEXT_VIEW(view)) return;
  Composer *composer = g_new0(Composer, 1);
  *composer = (Composer){key, file, start, end, insertion, FALSE};
  g_object_set_data_full(G_OBJECT(view), "polyvibe-composer", composer, g_free);
  g_signal_connect_object(gtk_text_view_get_buffer(GTK_TEXT_VIEW(view)), "insert-text",
                          G_CALLBACK(insert_text_for_view), view, 0);
  g_signal_connect(view, "preedit-changed", G_CALLBACK(preedit), composer);
  g_signal_connect(view, "paste-clipboard", G_CALLBACK(paste_clipboard), composer);
  GtkEventController *keys = gtk_event_controller_key_new();
  gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE);
  g_signal_connect(keys, "key-pressed", G_CALLBACK(key_pressed), composer);
  gtk_widget_add_controller(view, keys);
  GtkDropTarget *files = gtk_drop_target_new(GDK_TYPE_FILE_LIST, GDK_ACTION_COPY);
  gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(files), GTK_PHASE_CAPTURE);
  g_signal_connect(files, "drop", G_CALLBACK(drop), composer);
  gtk_widget_add_controller(view, GTK_EVENT_CONTROLLER(files));
}
