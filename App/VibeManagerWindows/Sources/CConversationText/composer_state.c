// The composer's field on Linux as the Mac draws it (#494): an outline, and, while it is empty,
// words that say what it is for or why it takes nothing. A `GtkTextView` has neither, and
// SwiftCrossUI takes its background away: a field that took no input was an empty area.
#include "CConversationText.h"
#include <gtk/gtk.h>

typedef struct {
  GtkWidget *label;
  gboolean wanted;
  gboolean composing;
} ComposerState;

static const char *STATE_KEY = "polyvibe-composer-state";

static void refresh(GtkTextView *view, ComposerState *state) {
  GtkTextBuffer *buffer = gtk_text_view_get_buffer(view);
  gboolean empty = gtk_text_buffer_get_char_count(buffer) == 0;
  gtk_widget_set_visible(state->label, state->wanted && empty && !state->composing);
}

// The words on one line where the field has the room, on several otherwise. A text view gives what
// lies over it its minimum width, a word's when it wraps: the width is asked for.
static void fit(GtkTextView *view, ComposerState *state) {
  int width = 0;
  gtk_widget_get_size_request(GTK_WIDGET(view), &width, NULL);
  if (width <= 0) width = gtk_widget_get_width(GTK_WIDGET(view));
  // Not laid out yet: as wide as 36 characters at most, see `polyvibe_composer_state`.
  if (width <= 0) return;
  PangoLayout *line = gtk_widget_create_pango_layout(
      state->label, gtk_label_get_text(GTK_LABEL(state->label)));
  int natural = 0;
  pango_layout_get_pixel_size(line, &natural, NULL);
  g_object_unref(line);
  // What it asked for without a width would keep it wider than a narrow field.
  gtk_label_set_width_chars(GTK_LABEL(state->label), -1);
  // Its margins, its padding and its border, on both sides.
  gtk_widget_set_size_request(state->label, CLAMP(width - 24, 1, natural + 2), -1);
}

static void resized(GtkTextView *view, GParamSpec *property, ComposerState *state) {
  (void)property;
  fit(view, state);
}

static void mapped(GtkTextView *view, ComposerState *state) { fit(view, state); }

static void preedit(GtkTextView *view, const char *text, ComposerState *state) {
  state->composing = text && *text;
  refresh(view, state);
}

static void changed(GtkTextBuffer *buffer, GtkTextView *view) {
  (void)buffer;
  ComposerState *state = g_object_get_data(G_OBJECT(view), STATE_KEY);
  if (state) refresh(view, state);
}

static void install_style(GtkWidget *view) {
  static gboolean installed = FALSE;
  if (installed) return;
  installed = TRUE;
  GtkCssProvider *provider = gtk_css_provider_new();
  gtk_css_provider_load_from_string(
      provider,
      "textview.polyvibe-composer { border: 1px solid alpha(currentColor, 0.3);"
      " border-radius: 6px; }"
      "textview.polyvibe-composer:focus-within { border-color: alpha(currentColor, 0.7); }"
      "textview.polyvibe-composer.polyvibe-closed { border-style: dashed; }");
  gtk_style_context_add_provider_for_display(gtk_widget_get_display(view),
                                             GTK_STYLE_PROVIDER(provider),
                                             GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  g_object_unref(provider);
}

static ComposerState *state_of(GtkTextView *view) {
  ComposerState *state = g_object_get_data(G_OBJECT(view), STATE_KEY);
  if (state) return state;
  state = g_new0(ComposerState, 1);
  install_style(GTK_WIDGET(view));
  gtk_widget_add_css_class(GTK_WIDGET(view), "polyvibe-composer");
  gtk_text_view_set_left_margin(view, 8);
  gtk_text_view_set_right_margin(view, 8);
  gtk_text_view_set_top_margin(view, 6);
  gtk_text_view_set_bottom_margin(view, 6);
  state->label = gtk_label_new(NULL);
  gtk_widget_add_css_class(state->label, "dim-label");
  gtk_label_set_xalign(GTK_LABEL(state->label), 0);
  gtk_label_set_wrap(GTK_LABEL(state->label), TRUE);
  gtk_label_set_max_width_chars(GTK_LABEL(state->label), 60);
  // A click on the words is a click in the field.
  gtk_widget_set_can_target(state->label, FALSE);
  gtk_text_view_add_overlay(view, state->label, 8, 0);
  g_object_set_data_full(G_OBJECT(view), STATE_KEY, state, g_free);
  g_signal_connect(view, "preedit-changed", G_CALLBACK(preedit), state);
  g_signal_connect(view, "notify::width-request", G_CALLBACK(resized), state);
  g_signal_connect(view, "map", G_CALLBACK(mapped), state);
  g_signal_connect_object(gtk_text_view_get_buffer(view), "changed", G_CALLBACK(changed), view, 0);
  return state;
}

void polyvibe_composer_state(void *widget, const char *placeholder, int editable) {
  if (!GTK_IS_TEXT_VIEW(widget)) return;
  GtkTextView *view = GTK_TEXT_VIEW(widget);
  ComposerState *state = state_of(view);
  state->wanted = placeholder && *placeholder;
  gtk_label_set_text(GTK_LABEL(state->label), placeholder ? placeholder : "");
  // Until the field has a width.
  glong length = placeholder ? g_utf8_strlen(placeholder, -1) : 0;
  gtk_label_set_width_chars(GTK_LABEL(state->label), (int)MIN(length, 36));
  fit(view, state);
  gtk_text_view_set_editable(view, editable);
  gtk_text_view_set_cursor_visible(view, editable);
  if (editable) {
    gtk_widget_remove_css_class(GTK_WIDGET(view), "polyvibe-closed");
  } else {
    gtk_widget_add_css_class(GTK_WIDGET(view), "polyvibe-closed");
  }
  gtk_accessible_update_property(GTK_ACCESSIBLE(view), GTK_ACCESSIBLE_PROPERTY_PLACEHOLDER,
                                 placeholder ? placeholder : "", GTK_ACCESSIBLE_PROPERTY_READ_ONLY,
                                 !editable, -1);
  refresh(view, state);
}

int polyvibe_composer_shows_placeholder(void *widget) {
  if (!GTK_IS_TEXT_VIEW(widget)) return 0;
  ComposerState *state = g_object_get_data(G_OBJECT(widget), STATE_KEY);
  return state && gtk_widget_get_visible(state->label);
}

typedef struct {
  GtkTextView *view;
  PolyvibeEditorHeight told;
  void *context;
  void (*release)(void *context);
  guint idle;
} EditorHeight;

static gboolean measure_editor(gpointer data) {
  EditorHeight *state = data;
  state->idle = 0;
  if (gtk_widget_get_width(GTK_WIDGET(state->view)) <= 0) return G_SOURCE_REMOVE;
  GtkTextBuffer *buffer = gtk_text_view_get_buffer(state->view);
  GtkTextIter end;
  gtk_text_buffer_get_end_iter(buffer, &end);
  int y = 0, height = 0;
  gtk_text_view_get_line_yrange(state->view, &end, &y, &height);
  // Its margins, then its padding and its border, on both sides.
  state->told(state->context, y + height + gtk_text_view_get_top_margin(state->view) +
                                  gtk_text_view_get_bottom_margin(state->view) + 6);
  gtk_text_view_scroll_mark_onscreen(state->view, gtk_text_buffer_get_insert(buffer));
  return G_SOURCE_REMOVE;
}

// Behind what draws the text: GTK has then laid all its lines out, and the letter is on screen.
static void measure_editor_soon(EditorHeight *state) {
  if (!state->idle) state->idle = g_idle_add_full(G_PRIORITY_LOW, measure_editor, state, NULL);
}

static void editor_changed(GtkTextBuffer *buffer, GtkTextView *view) {
  (void)buffer;
  EditorHeight *state = g_object_get_data(G_OBJECT(view), "polyvibe-editor-height");
  if (state) measure_editor_soon(state);
}

static void editor_resized(GtkTextView *view, GParamSpec *property, EditorHeight *state) {
  (void)view;
  (void)property;
  measure_editor_soon(state);
}

static void editor_mapped(GtkTextView *view, EditorHeight *state) {
  (void)view;
  measure_editor_soon(state);
}

static void editor_gone(gpointer data) {
  EditorHeight *state = data;
  if (state->idle) g_source_remove(state->idle);
  if (state->release) state->release(state->context);
  g_free(state);
}

void polyvibe_editor_follow(void *widget, PolyvibeEditorHeight told, void *context,
                            void (*release)(void *context)) {
  if (!GTK_IS_TEXT_VIEW(widget)) {
    if (release) release(context);
    return;
  }
  EditorHeight *state = g_new0(EditorHeight, 1);
  *state = (EditorHeight){.view = widget, .told = told, .context = context, .release = release};
  g_object_set_data_full(G_OBJECT(widget), "polyvibe-editor-height", state, editor_gone);
  g_signal_connect(widget, "notify::width-request", G_CALLBACK(editor_resized), state);
  g_signal_connect(widget, "map", G_CALLBACK(editor_mapped), state);
  g_signal_connect_object(gtk_text_view_get_buffer(widget), "changed", G_CALLBACK(editor_changed),
                          widget, 0);
}

// `gtk_text_view_size_allocate` skips its adjustment while that is animated, as it is by a scroll to
// the caret: the page stayed that of the field before it grew, its first lines out of sight and as
// much empty room under the last one. At the animation's end, the text is given its size again.
static void scrolled(GtkAdjustment *place, GtkWidget *text) {
  int height = gtk_widget_get_height(text);
  if (height > 0 && ABS(gtk_adjustment_get_page_size(place) - height) >= 1)
    gtk_widget_queue_allocate(text);
}

// Lines laid out above the page move the text, then its adjustment (`changed_handler` of
// gtktextview.c, GTK 4.14). Text shorter than its page has nowhere to scroll: the adjustment stays
// at 0 and says nothing, and the text stayed drawn above the page, out of sight. Told its value
// again, the text goes back to it.
static gboolean agree(gpointer text) {
  GtkAdjustment *place = gtk_scrollable_get_vadjustment(GTK_SCROLLABLE(text));
  GdkRectangle seen;
  gtk_text_view_get_visible_rect(text, &seen);
  if (place && gtk_widget_get_mapped(text) &&
      seen.y != (int)gtk_adjustment_get_value(place) - gtk_text_view_get_top_margin(text))
    g_signal_emit_by_name(place, "value-changed");
  g_object_set_data(text, "polyvibe-agrees", NULL);
  return G_SOURCE_REMOVE;
}

// Once the layout under way is over, before it is drawn.
static void laid_out(GtkAdjustment *place, GtkWidget *text) {
  (void)place;
  if (g_object_get_data(G_OBJECT(text), "polyvibe-agrees")) return;
  g_object_set_data(G_OBJECT(text), "polyvibe-agrees", text);
  g_idle_add_full(G_PRIORITY_HIGH_IDLE, agree, g_object_ref(text), g_object_unref);
}

void polyvibe_text_keeps_page(void *widget) {
  if (!GTK_IS_TEXT_VIEW(widget)) return;
  GtkAdjustment *place = gtk_scrollable_get_vadjustment(GTK_SCROLLABLE(widget));
  if (!place) return;
  g_signal_connect_object(place, "value-changed", G_CALLBACK(scrolled), widget, 0);
  g_signal_connect_object(place, "changed", G_CALLBACK(laid_out), widget, 0);
}

// New text has no height until GTK lays it out, which it can leave to the drawing itself: the frame
// is then drawn with its grounds and icons at the top and its text out of sight (see `agree`), and
// stays so while the window's other views are made. Seen between GTK's own layout and the drawing.
//
// Without heights, GTK takes the last line for the one at the top, and lays out from there down:
// the value told again would lay out nothing. So the whole text is asked for, from its start: the
// margin changed and put back makes GTK lay it out again even if it thinks it has, and the new
// allocation has it done before this frame is drawn. The offset is put right after that.
static void settle(GdkFrameClock *clock, GtkWidget *text) {
  (void)clock;
  GtkTextView *view = GTK_TEXT_VIEW(text);
  GtkTextBuffer *buffer = gtk_text_view_get_buffer(view);
  GtkAdjustment *place = gtk_scrollable_get_vadjustment(GTK_SCROLLABLE(text));
  if (!place || !gtk_widget_get_mapped(text) || gtk_widget_get_height(text) <= 0) return;
  if (gtk_text_buffer_get_char_count(buffer) == 0) return;
  // What depends on its width is set before the drawing too: told once the application is idle, it
  // was drawn for the width before for as long.
  int width = gtk_widget_get_width(text);
  gboolean widened = width != GPOINTER_TO_INT(g_object_get_data(G_OBJECT(text), "polyvibe-width"));
  if (widened) {
    g_object_set_data(G_OBJECT(text), "polyvibe-width", GINT_TO_POINTER(width));
    g_signal_emit_by_name(text, POLYVIBE_TEXT_WIDENS);
  }
  GtkTextIter first;
  int top = 0, height = 0;
  gtk_text_buffer_get_start_iter(buffer, &first);
  gtk_text_view_get_line_yrange(view, &first, &top, &height);
  if (height == 0 || widened) {
    // Not for ever: each try asks for a frame.
    int tries = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(text), "polyvibe-settles"));
    if (tries >= 8) return;
    g_object_set_data(G_OBJECT(text), "polyvibe-settles", GINT_TO_POINTER(tries + 1));
    int margin = gtk_text_view_get_bottom_margin(view);
    gtk_text_view_set_bottom_margin(view, margin + 1);
    gtk_text_view_set_bottom_margin(view, margin);
    GtkTextMark *start = gtk_text_buffer_create_mark(buffer, NULL, &first, TRUE);
    gtk_text_view_scroll_to_mark(view, start, 0, FALSE, 0, 0);
    gtk_text_buffer_delete_mark(buffer, start);
    gtk_widget_queue_allocate(text);
    return;
  }
  g_object_set_data(G_OBJECT(text), "polyvibe-settles", NULL);
  GdkRectangle seen;
  gtk_text_view_get_visible_rect(view, &seen);
  if (seen.y != (int)gtk_adjustment_get_value(place) - gtk_text_view_get_top_margin(view))
    g_signal_emit_by_name(place, "value-changed");
}

static void settle_realized(GtkWidget *text, gpointer data) {
  (void)data;
  GdkFrameClock *clock = gtk_widget_get_frame_clock(text);
  if (clock)
    g_signal_connect_object(clock, "layout", G_CALLBACK(settle), text, G_CONNECT_AFTER);
}

static void settle_unrealized(GtkWidget *text, gpointer data) {
  (void)data;
  GdkFrameClock *clock = gtk_widget_get_frame_clock(text);
  if (clock) g_signal_handlers_disconnect_by_func(clock, G_CALLBACK(settle), text);
}

void polyvibe_text_settles(void *widget) {
  if (!GTK_IS_TEXT_VIEW(widget)) return;
  if (!g_signal_lookup(POLYVIBE_TEXT_WIDENS, GTK_TYPE_TEXT_VIEW))
    g_signal_new(POLYVIBE_TEXT_WIDENS, GTK_TYPE_TEXT_VIEW, G_SIGNAL_RUN_LAST, 0, NULL, NULL, NULL,
                 G_TYPE_NONE, 0);
  g_signal_connect(widget, "realize", G_CALLBACK(settle_realized), NULL);
  g_signal_connect(widget, "unrealize", G_CALLBACK(settle_unrealized), NULL);
  if (gtk_widget_get_realized(widget)) settle_realized(widget, NULL);
}

void polyvibe_editor_slot(void *widget) {
  if (!GTK_IS_SCROLLED_WINDOW(widget)) return;
  GtkWidget *text = gtk_scrolled_window_get_child(widget);
  if (text) polyvibe_text_keeps_page(text);
  gtk_scrolled_window_set_policy(widget, GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
  gtk_widget_set_focusable(widget, FALSE);
}

int polyvibe_editor_shows_caret(void *widget) {
  if (!GTK_IS_TEXT_VIEW(widget)) return 0;
  GtkTextView *view = widget;
  GtkTextIter caret;
  GtkTextBuffer *buffer = gtk_text_view_get_buffer(view);
  gtk_text_buffer_get_iter_at_mark(buffer, &caret, gtk_text_buffer_get_insert(buffer));
  GdkRectangle place, shown;
  gtk_text_view_get_iter_location(view, &caret, &place);
  gtk_text_view_get_visible_rect(view, &shown);
  return place.y >= shown.y - 1 && place.y + place.height <= shown.y + shown.height + 1;
}
