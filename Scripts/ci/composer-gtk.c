// Exercises the same GtkTextView signals used in the application, under the proof's Wayland compositor.
#include "CConversationText.h"
#include <gtk/gtk.h>
#include <string.h>

static int pastes, text_count, image_count;
static const char *expected;
static int key(unsigned int symbol) { return 0; }
static void file(const char *path) {}
static void *start(void) { return &pastes; }
static int insertion(void *session, const char *text, const char *selection) {
  g_assert_true(session == &pastes);
  g_assert_cmpstr(text, ==, expected);
  ++text_count;
  return strlen(text) < 1000;
}
static void finish(void *session, const unsigned char *png, unsigned long length) {
  g_assert_true(session == &pastes);
  if (png) {
    g_assert_cmpuint(length, >, 8);
    g_assert_cmpmem(png, 8, "\x89PNG\r\n\x1a\n", 8);
    ++image_count;
  }
  ++pastes;
}
static void paste(GtkWidget *view) {
  int previous = pastes;
  g_signal_emit_by_name(view, "paste-clipboard");
  while (previous == pastes) g_main_context_iteration(NULL, TRUE);
}

static GtkWidget *label_in(GtkWidget *widget) {
  if (GTK_IS_LABEL(widget)) return widget;
  for (GtkWidget *child = gtk_widget_get_first_child(widget); child;
       child = gtk_widget_get_next_sibling(child)) {
    GtkWidget *label = label_in(child);
    if (label) return label;
  }
  return NULL;
}

int main(void) {
  gtk_init();
  GtkWidget *view = gtk_text_view_new();
  g_object_ref_sink(view);
  polyvibe_composer_connect(view, key, file, start, finish, insertion);
  GtkTextBuffer *buffer = gtk_text_view_get_buffer(GTK_TEXT_VIEW(view));
  GdkClipboard *clipboard = gtk_widget_get_clipboard(view);

  // The field that takes nothing is still drawn, and says why (#494).
  polyvibe_composer_state(view, "The session is stopped.", 0);
  g_assert_true(gtk_widget_has_css_class(view, "polyvibe-composer"));
  g_assert_true(polyvibe_composer_shows_placeholder(view));
  g_assert_false(gtk_text_view_get_editable(GTK_TEXT_VIEW(view)));
  // On one line, not one word under the other: the text view gives it its minimum width.
  GtkWidget *words = label_in(view);
  g_assert_nonnull(words);
  int least = 0;
  gtk_widget_measure(words, GTK_ORIENTATION_HORIZONTAL, -1, &least, NULL, NULL, NULL);
  g_assert_cmpint(least, >=, 100);
  // Long words: on one line in a wide field, on several in a narrow one, never wider than it (#881).
  polyvibe_composer_state(view, "Describe the task: it will be the agent's first message…", 1);
  int heights[2] = {0, 0};
  const int widths[2] = {800, 200};
  for (int i = 0; i < 2; i++) {
    gtk_widget_set_size_request(view, widths[i], 84);
    gtk_widget_measure(words, GTK_ORIENTATION_HORIZONTAL, -1, &least, NULL, NULL, NULL);
    g_assert_cmpint(least, <, widths[i]);
    gtk_widget_measure(words, GTK_ORIENTATION_VERTICAL, least, &heights[i], NULL, NULL, NULL);
  }
  g_assert_cmpint(heights[1], >, heights[0]);
  gtk_label_set_wrap(GTK_LABEL(words), FALSE);
  int line = 0;
  gtk_widget_measure(words, GTK_ORIENTATION_VERTICAL, -1, &line, NULL, NULL, NULL);
  g_assert_cmpint(heights[0], ==, line);
  gtk_label_set_wrap(GTK_LABEL(words), TRUE);
  polyvibe_composer_state(view, "Write to the agent…", 1);
  g_assert_true(gtk_text_view_get_editable(GTK_TEXT_VIEW(view)));
  gtk_text_buffer_set_text(buffer, "a", -1);
  g_assert_false(polyvibe_composer_shows_placeholder(view));
  gtk_text_buffer_set_text(buffer, "", 0);
  g_assert_true(polyvibe_composer_shows_placeholder(view));

  char *large = g_strnfill(100000, 'x');
  gtk_text_buffer_set_text(buffer, large, -1);
  g_assert_cmpint(text_count, ==, 0);
  g_assert_cmpint(gtk_text_buffer_get_char_count(buffer), ==, 100000);
  gtk_text_buffer_set_text(buffer, "", 0);
  expected = large;
  gdk_clipboard_set_text(clipboard, expected);
  paste(view);
  g_assert_cmpint(text_count, ==, 1);
  g_assert_cmpint(gtk_text_buffer_get_char_count(buffer), ==, 0);
  expected = "日本語 é";
  gdk_clipboard_set_text(clipboard, expected);
  paste(view);
  g_assert_cmpint(gtk_text_buffer_get_char_count(buffer), ==, 5);

  GBytes *pixel = g_bytes_new_static("\xff\xff\xff\xff", 4);
  GdkTexture *texture = gdk_memory_texture_new(1, 1, GDK_MEMORY_R8G8B8A8, pixel, 4);
  gdk_clipboard_set_texture(clipboard, texture);
  paste(view);
  g_assert_cmpint(image_count, ==, 1);
  g_object_unref(texture);
  g_bytes_unref(pixel);
  g_free(large);
  g_object_unref(view);
  return 0;
}
