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

static void wait_half_a_second(void) {
  for (gint64 until = g_get_monotonic_time() + 500000; g_get_monotonic_time() < until;)
    if (!g_main_context_iteration(NULL, FALSE)) g_usleep(5000);
}

static void told(void *context, int height) { *(int *)context = height; }

// The field in its scrolled window (#892): as high as it is given whatever its text, the caret in
// sight, and the height its text needs told, more for more of it.
static void scrolls_a_long_text(void) {
  GtkWidget *window = gtk_window_new(), *slot = gtk_scrolled_window_new();
  GtkWidget *view = gtk_text_view_new();
  gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(view), GTK_WRAP_WORD_CHAR);
  gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(slot), view);
  polyvibe_editor_slot(slot);
  g_assert_false(gtk_widget_get_focusable(slot));
  gtk_widget_set_size_request(slot, 300, 100);
  // Sway makes the window as wide as the screen: not the field.
  gtk_widget_set_halign(slot, GTK_ALIGN_START);
  gtk_widget_set_valign(slot, GTK_ALIGN_START);
  gtk_window_set_child(GTK_WINDOW(window), slot);
  int needed = 0, before = 0;
  polyvibe_editor_follow(view, told, &needed, NULL);
  gtk_window_present(GTK_WINDOW(window));
  GtkTextBuffer *buffer = gtk_text_view_get_buffer(GTK_TEXT_VIEW(view));
  const int lines[3] = {1, 3, 60};
  for (int i = 0; i < 3; i++) {
    const int length = lines[i] * 60;
    char *words = g_strnfill(length, 'x');
    for (int at = 5; at < length; at += 6) words[at] = ' ';
    needed = 0;
    gtk_text_buffer_set_text(buffer, words, -1);
    GtkTextIter end;
    gtk_text_buffer_get_end_iter(buffer, &end);
    gtk_text_buffer_place_cursor(buffer, &end);
    while (!needed) g_main_context_iteration(NULL, TRUE);
    // The scroll asked for is made at the next frame.
    wait_half_a_second();
    g_assert_cmpint(needed, >, before);
    before = needed;
    g_assert_cmpint(gtk_widget_get_height(view), <=, 100);
    g_assert_true(polyvibe_editor_shows_caret(view));
    g_free(words);
  }
  g_assert_cmpint(needed, >, 400);
  // Made higher while it scrolls to the caret, as after a long paste: its text ends at its foot, with
  // no empty room under the last line.
  GtkAdjustment *place = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(slot));
  g_assert_cmpfloat(gtk_adjustment_get_value(place), >, 0);
  gtk_adjustment_set_value(place, 0);
  wait_half_a_second();
  gtk_text_view_scroll_mark_onscreen(GTK_TEXT_VIEW(view), gtk_text_buffer_get_insert(buffer));
  while (gtk_adjustment_get_value(place) <= 0) g_main_context_iteration(NULL, TRUE);
  gtk_widget_set_size_request(slot, 300, 300);
  wait_half_a_second();
  g_assert_cmpfloat(gtk_adjustment_get_page_size(place), >, 200);
  g_assert_cmpfloat(gtk_adjustment_get_value(place), <=,
                    gtk_adjustment_get_upper(place) - gtk_adjustment_get_page_size(place) + 1);
  g_assert_true(polyvibe_editor_shows_caret(view));
  gtk_window_destroy(GTK_WINDOW(window));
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
  scrolls_a_long_text();
  return 0;
}
