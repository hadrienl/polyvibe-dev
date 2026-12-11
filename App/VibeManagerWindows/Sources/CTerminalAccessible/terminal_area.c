// The terminal's drawing area on Linux, readable by screen readers (#744): a `GtkDrawingArea`
// whose class implements `GtkAccessibleText` (GTK 4.14), an interface GObject classes implement
// in C. It holds the text Swift gives it — the history, then the screen, one line per row — and
// tells assistive technologies of each change and of the cursor, which Orca reads over AT-SPI.
#include "CTerminalAccessible.h"

#include <gtk/gtk.h>
#include <string.h>

#define POLYVIBE_TYPE_TERMINAL_AREA (polyvibe_terminal_area_get_type())
G_DECLARE_FINAL_TYPE(PolyvibeTerminalArea, polyvibe_terminal_area, POLYVIBE, TERMINAL_AREA,
                     GtkDrawingArea)

struct _PolyvibeTerminalArea {
  GtkDrawingArea parent_instance;
  GString *text;
  // Characters, as GTK counts offsets: Unicode code points.
  guint length;
  guint caret;
  // Whether the text changed since the caret was told: GTK's own text widgets tell the caret
  // after each edit, even where it ends at the same offset.
  gboolean edited;
};

static void polyvibe_terminal_area_accessible_text_init(GtkAccessibleTextInterface *iface);

G_DEFINE_FINAL_TYPE_WITH_CODE(
    PolyvibeTerminalArea, polyvibe_terminal_area, GTK_TYPE_DRAWING_AREA,
    G_IMPLEMENT_INTERFACE(GTK_TYPE_ACCESSIBLE_TEXT, polyvibe_terminal_area_accessible_text_init))

static void polyvibe_terminal_area_finalize(GObject *object) {
  PolyvibeTerminalArea *self = (PolyvibeTerminalArea *)object;
  g_string_free(self->text, TRUE);
  G_OBJECT_CLASS(polyvibe_terminal_area_parent_class)->finalize(object);
}

static void polyvibe_terminal_area_class_init(PolyvibeTerminalAreaClass *klass) {
  G_OBJECT_CLASS(klass)->finalize = polyvibe_terminal_area_finalize;
  gtk_widget_class_set_accessible_role(GTK_WIDGET_CLASS(klass), GTK_ACCESSIBLE_ROLE_TERMINAL);
}

static void polyvibe_terminal_area_init(PolyvibeTerminalArea *self) {
  self->text = g_string_new("");
  self->length = 0;
  self->caret = 0;
}

void *polyvibe_terminal_area_new(void) {
  return g_object_new(POLYVIBE_TYPE_TERMINAL_AREA, NULL);
}

// The byte where character `offset` starts, the end past the last one.
static gsize byte_at(PolyvibeTerminalArea *self, guint offset) {
  if (offset >= self->length) return self->text->len;
  return (gsize)(g_utf8_offset_to_pointer(self->text->str, offset) - self->text->str);
}

// A copy of characters [start, end), NUL-terminated, as GTK's AT-SPI code reads it.
static GBytes *slice(PolyvibeTerminalArea *self, guint start, guint end) {
  if (end > self->length) end = self->length;
  if (start > end) start = end;
  gsize from = byte_at(self, start);
  gsize to = byte_at(self, end);
  char *copy = g_malloc(to - from + 1);
  memcpy(copy, self->text->str + from, to - from);
  copy[to - from] = '\0';
  return g_bytes_new_take(copy, to - from + 1);
}

static GBytes *get_contents(GtkAccessibleText *text, guint start, guint end) {
  return slice((PolyvibeTerminalArea *)text, start, end);
}

static gboolean is_space(gunichar c) { return g_unichar_isspace(c); }

static GBytes *get_contents_at(
    GtkAccessibleText *text, guint offset, GtkAccessibleTextGranularity granularity, guint *start,
    guint *end) {
  PolyvibeTerminalArea *self = (PolyvibeTerminalArea *)text;
  if (offset > self->length) offset = self->length;
  const char *str = self->text->str;
  const char *at = str + byte_at(self, offset);
  guint from = offset;
  guint to = offset;
  switch (granularity) {
    case GTK_ACCESSIBLE_TEXT_GRANULARITY_CHARACTER:
      to = offset < self->length ? offset + 1 : offset;
      break;
    case GTK_ACCESSIBLE_TEXT_GRANULARITY_WORD: {
      // From the start of the word at the offset to the start of the next one, as GTK's text
      // views count words: the spaces after a word are its own.
      const char *p = at;
      gboolean starts_word =
          *p && !is_space(g_utf8_get_char(p)) &&
          (p == str || is_space(g_utf8_get_char(g_utf8_prev_char(p))));
      if (!starts_word) {
        while (p > str && is_space(g_utf8_get_char(g_utf8_prev_char(p)))) {
          p = g_utf8_prev_char(p);
          from--;
        }
        while (p > str && !is_space(g_utf8_get_char(g_utf8_prev_char(p)))) {
          p = g_utf8_prev_char(p);
          from--;
        }
      }
      const char *q = at;
      while (*q && !is_space(g_utf8_get_char(q))) {
        q = g_utf8_next_char(q);
        to++;
      }
      while (*q && is_space(g_utf8_get_char(q))) {
        q = g_utf8_next_char(q);
        to++;
      }
      break;
    }
    case GTK_ACCESSIBLE_TEXT_GRANULARITY_SENTENCE:
    case GTK_ACCESSIBLE_TEXT_GRANULARITY_LINE:
    case GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH:
    default: {
      // A line runs to the next one, its newline included, as a text view reports it; a
      // terminal's sentences and paragraphs are its lines.
      const char *p = at;
      while (p > str && *(p - 1) != '\n') {
        p = g_utf8_prev_char(p);
        from--;
      }
      const char *q = at;
      while (*q && *q != '\n') {
        q = g_utf8_next_char(q);
        to++;
      }
      if (*q == '\n') to++;
      break;
    }
  }
  *start = from;
  *end = to;
  return slice(self, from, to);
}

static guint get_caret_position(GtkAccessibleText *text) {
  return ((PolyvibeTerminalArea *)text)->caret;
}

static gboolean get_selection(GtkAccessibleText *text, gsize *n_ranges,
                              GtkAccessibleTextRange **ranges) {
  *n_ranges = 0;
  *ranges = NULL;
  return FALSE;
}

// No attributes; empty lists, which GTK's AT-SPI code walks to their end.
static gboolean get_attributes(GtkAccessibleText *text, guint offset, gsize *n_ranges,
                               GtkAccessibleTextRange **ranges, char ***names, char ***values) {
  *n_ranges = 0;
  *ranges = NULL;
  *names = g_new0(char *, 1);
  *values = g_new0(char *, 1);
  return FALSE;
}

static void get_default_attributes(GtkAccessibleText *text, char ***names, char ***values) {
  *names = g_new0(char *, 1);
  *values = g_new0(char *, 1);
}

static void polyvibe_terminal_area_accessible_text_init(GtkAccessibleTextInterface *iface) {
  iface->get_contents = get_contents;
  iface->get_contents_at = get_contents_at;
  iface->get_caret_position = get_caret_position;
  iface->get_selection = get_selection;
  iface->get_attributes = get_attributes;
  iface->get_default_attributes = get_default_attributes;
}

void polyvibe_terminal_area_replace(void *widget, unsigned int start, unsigned int removed,
                                    const char *inserted, size_t length) {
  g_return_if_fail(POLYVIBE_IS_TERMINAL_AREA(widget));
  PolyvibeTerminalArea *self = (PolyvibeTerminalArea *)widget;
  self->edited = TRUE;
  if (start > self->length) start = self->length;
  if (removed > self->length - start) removed = self->length - start;
  gsize from = byte_at(self, start);
  if (removed > 0) {
    // Told before the text goes: the removed text is read for the event.
    gtk_accessible_text_update_contents(GTK_ACCESSIBLE_TEXT(self),
                                        GTK_ACCESSIBLE_TEXT_CONTENT_CHANGE_REMOVE, start,
                                        start + removed);
    gsize to = byte_at(self, start + removed);
    g_string_erase(self->text, (gssize)from, (gssize)(to - from));
    self->length -= removed;
    if (self->caret > start + removed) {
      self->caret -= removed;
    } else if (self->caret > start) {
      self->caret = start;
    }
  }
  if (inserted != NULL && length > 0) {
    // Every byte counted, as every byte is inserted.
    guint count = (guint)g_utf8_pointer_to_offset(inserted, inserted + length);
    g_string_insert_len(self->text, (gssize)from, inserted, (gssize)length);
    self->length += count;
    if (self->caret >= start) self->caret += count;
    // Told after the text is in: the inserted text is read for the event.
    gtk_accessible_text_update_contents(GTK_ACCESSIBLE_TEXT(self),
                                        GTK_ACCESSIBLE_TEXT_CONTENT_CHANGE_INSERT, start,
                                        start + count);
  }
}

void polyvibe_terminal_area_set_caret(void *widget, unsigned int caret) {
  g_return_if_fail(POLYVIBE_IS_TERMINAL_AREA(widget));
  PolyvibeTerminalArea *self = (PolyvibeTerminalArea *)widget;
  if (caret > self->length) caret = self->length;
  if (caret == self->caret && !self->edited) return;
  self->caret = caret;
  self->edited = FALSE;
  gtk_accessible_text_update_caret_position(GTK_ACCESSIBLE_TEXT(self));
}

unsigned int polyvibe_terminal_area_length(void *widget) {
  g_return_val_if_fail(POLYVIBE_IS_TERMINAL_AREA(widget), 0);
  return ((PolyvibeTerminalArea *)widget)->length;
}
