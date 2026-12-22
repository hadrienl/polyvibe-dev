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

typedef struct {
  GtkTextView *view;
  void *session;
  ComposerInsertion insertion;
  ComposerPasteEnd end;
} TextPaste;

static void text_ready(GObject *source, GAsyncResult *result, gpointer data) {
  TextPaste *paste = data;
  char *text = gdk_clipboard_read_text_finish(GDK_CLIPBOARD(source), result, NULL);
  GtkTextBuffer *buffer = gtk_text_view_get_buffer(paste->view);
  GtkTextIter start, end;
  gboolean selected = gtk_text_buffer_get_selection_bounds(buffer, &start, &end);
  char *selection = selected ? gtk_text_buffer_get_text(buffer, &start, &end, TRUE) : NULL;
  if (text && gtk_text_view_get_editable(paste->view) &&
      paste->insertion(paste->session, text, selection)) {
    gtk_text_buffer_begin_user_action(buffer);
    if (selected) gtk_text_buffer_delete_selection(buffer, TRUE, TRUE);
    gtk_text_buffer_insert_interactive_at_cursor(buffer, text, -1, TRUE);
    gtk_text_buffer_end_user_action(buffer);
  }
  g_free(selection);
  g_free(text);
  paste->end(paste->session, NULL, 0);
  g_object_unref(paste->view);
  g_free(paste);
}

static void paste_clipboard(GtkTextView *view, Composer *composer) {
  GdkClipboard *clipboard = gtk_widget_get_clipboard(GTK_WIDGET(view));
  GdkContentFormats *formats = gdk_clipboard_get_formats(clipboard);
  gboolean image = gdk_content_formats_contain_gtype(formats, GDK_TYPE_TEXTURE);
  if (!image && !gdk_content_formats_contain_gtype(formats, G_TYPE_STRING)) return;
  void *session = composer->start();
  if (!session) return;
  g_signal_stop_emission_by_name(view, "paste-clipboard");
  if (image) {
    Paste *paste = g_new(Paste, 1);
    paste->session = session;
    paste->end = composer->end;
    gdk_clipboard_read_texture_async(clipboard, NULL, texture_ready, paste);
  } else {
    TextPaste *paste = g_new(TextPaste, 1);
    *paste = (TextPaste){g_object_ref(view), session, composer->insertion, composer->end};
    gdk_clipboard_read_text_async(clipboard, NULL, text_ready, paste);
  }
}

void polyvibe_composer_connect(void *widget, ComposerKey key, ComposerFile file,
                               ComposerPasteStart start, ComposerPasteEnd end, ComposerInsertion insertion) {
  GtkWidget *view = GTK_WIDGET(widget);
  if (!GTK_IS_TEXT_VIEW(view)) return;
  Composer *composer = g_new0(Composer, 1);
  *composer = (Composer){key, file, start, end, insertion, FALSE};
  g_object_set_data_full(G_OBJECT(view), "polyvibe-composer", composer, g_free);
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
