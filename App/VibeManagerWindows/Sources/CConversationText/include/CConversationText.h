// The conversation's text view on Linux (#495): the styles of its text, made in C because GTK
// sets a tag's properties through variadic functions Swift cannot call. Widgets and tags are
// passed as opaque pointers: GTK's types are SwiftCrossUI's module's to Swift, not this one's.
#ifndef C_CONVERSATION_TEXT_H
#define C_CONVERSATION_TEXT_H

/// A new `GtkTextTag *` named `name`, added to `table` (a `GtkTextTagTable *`), which owns it.
/// `family` and `foreground` may be NULL: left as the view's. Colours are CSS colours (`#rrggbb`);
/// `scale` multiplies the view's font size.
void *polyvibe_text_tag_new(void *table, const char *name, int bold, int italic,
                            int strikethrough, int underline, double scale, const char *family,
                            const char *foreground);
/// A tag of a paragraph: the space above and below it, in pixels. Its margins come after.
void *polyvibe_paragraph_tag_new(void *table, const char *name, int above, int below);
/// `hanging`: how far the lines after the first start from it.
void polyvibe_paragraph_tag_margins(void *tag, int left, int right, int hanging);
/// The columns of a table's row: where each cell after the first starts, from the text's side.
void polyvibe_paragraph_tag_tabs(void *tag, const int *stops, int count);
/// A line in the middle of its column; the empty line between two blocks, no higher than a hair.
void polyvibe_paragraph_tag_center(void *tag);
/// A line written from the right of its column.
void polyvibe_paragraph_tag_trail(void *tag);
void polyvibe_paragraph_tag_flatten(void *tag);
/// A line whose words are drawn elsewhere (`polyvibe_text_cells`): they stay in the text, for the
/// selection, a copy and a screen reader, without a height or a colour.
void polyvibe_paragraph_tag_veil(void *tag);
/// The ground behind the words of a tag, a CSS colour.
void polyvibe_text_tag_background(void *tag, const char *color);
/// A tag whose text stays in the page, copied by nobody: an icon is drawn for it.
void *polyvibe_hidden_tag_new(void *table, const char *name);
/// How wide a text is on one line, in pixels.
int polyvibe_text_width(void *view, const char *text, const char *family, int bold, double scale);

/// A ground behind the lines from the character `start` to `end`: its sides from those of the
/// view, how far under the top of the first line and over the bottom of the last one it stops, in
/// pixels, and its colours (0xRRGGBBAA, no alpha for none).
typedef struct {
  int start, end;
  double left, right, top, bottom, radius;
  /// Instead of its lines', when it is not 0.
  double height;
  unsigned int fill, border;
  /// A thin line at half the height of the first line's letters.
  int through;
} PolyvibeTextBand;
/// Those drawn under the text of a `GtkTextView`, in order, in place of those before.
void polyvibe_text_bands(void *view, const PolyvibeTextBand *bands, unsigned long count);

/// An icon on the line of the character `at`, in the middle of its height: `x` from the left of the
/// view, or from its right to the icon's when it is negative; its name in the desktop's theme.
typedef struct {
  int at;
  double x;
  const char *name;
  unsigned int color;
} PolyvibeTextIcon;
/// Those drawn beside the text, in place of those before.
void polyvibe_text_icons(void *view, const PolyvibeTextIcon *icons, unsigned long count);

/// A cell of a table wider than its column (#913), its words wrapped, drawn over the line that
/// holds its row.
typedef struct {
  /// The characters of its row.
  int start, end;
  /// From the left of the view, and from the top of the row's line.
  double x, y;
  int width;
  /// Pango's markup.
  const char *markup;
} PolyvibeTextCell;
/// Those drawn, in place of those before. `selection` is the ground of a row that is selected.
void polyvibe_text_cells(void *view, const PolyvibeTextCell *cells, unsigned long count,
                         unsigned int color, unsigned int selection);
/// An image over the words of a line (#913), in the room kept above them.
typedef struct {
  int at;
  double x, y, width, height;
  /// A `GdkTexture`; `NULL` while it is read: its ground alone.
  void *texture;
} PolyvibeTextPicture;
void polyvibe_text_pictures(void *view, const PolyvibeTextPicture *pictures, unsigned long count,
                            unsigned int ground);
/// A PNG as a `GdkTexture`, owned by the caller; `NULL` when it is not one.
void *polyvibe_texture_new(const void *png, unsigned long length);
void polyvibe_texture_free(void *texture);
/// The height of a cell's words, wrapped.
int polyvibe_text_cell_height(void *view, const char *markup, int width);
/// The cell whose words are under a point of the widget, and the byte of them; -1 for none.
int polyvibe_text_cell_at(void *view, double x, double y, int *byte);
/// The one offered where the pointer is, over the others; `NULL` for none.
void polyvibe_text_pointed_icon(void *view, const PolyvibeTextIcon *icon);
/// The menu of a text view: `opening` is told the character it is about to open on, under the pointer
/// or at the caret, and sets the entries; `chosen` the index of one of them.
void polyvibe_text_menu_connect(void *view, void (*opening)(void *context, int offset),
                                void (*chosen)(void *context, int index), void *context);
/// The entries added under its own ones.
void polyvibe_text_menu_entries(void *view, const char *const *titles, int count);

/// The overview beside the conversation (#903): a `GtkWidget *` that shows a picture of the
/// conversation, the icons of its moments and the frame of what is read, each kept until it is given
/// again. Colours are 0xRRGGBBAA.
void *polyvibe_overview_new(void);
/// `width` by `height` pixels, premultiplied, blue in the lowest byte: copied. They fill the widget.
void polyvibe_overview_picture(void *overview, const unsigned int *pixels, int width, int height);
typedef struct {
  /// Its middle, from the top.
  double y;
  const char *name;
  /// How many it stands for: told beside it from two.
  int count;
  unsigned int color;
} PolyvibeOverviewIcon;
void polyvibe_overview_icons(void *overview, const PolyvibeOverviewIcon *icons, unsigned long count);
/// The part read; none without a height.
void polyvibe_overview_frame(void *overview, double top, double height, unsigned int color);
/// The line on its left, the colour of the counts, how opaque the picture is, and the outline that
/// says it has the keyboard, with no alpha for none.
void polyvibe_overview_look(void *overview, unsigned int border, unsigned int text, double opacity,
                            unsigned int outline);
/// The style sheet of what is around it, in place of the one before.
void polyvibe_overview_style(const char *css);
/// A scale that goes from 0 to 100, down.
void *polyvibe_overview_scale_new(void);

/// The family of the monospaced font the desktop chose (`org.gnome.desktop.interface
/// monospace-font-name`, Adwaita Mono on GNOME 47+), or NULL when no desktop says: to free with
/// `g_free`.
char *polyvibe_monospace_family(void);

typedef int (*ComposerKey)(unsigned int key);
typedef int (*ComposerInsertion)(void *session, const char *text, const char *selection);
typedef void (*ComposerFile)(const char *path);
typedef void *(*ComposerPasteStart)(void);
typedef void (*ComposerPasteEnd)(void *session, const unsigned char *png, unsigned long length);
void polyvibe_composer_connect(void *widget, ComposerKey key, ComposerFile file,
                               ComposerPasteStart start, ComposerPasteEnd end, ComposerInsertion insertion);

/// The composer's field: its outline, the words shown while it is empty, whether it is written in.
void polyvibe_composer_state(void *widget, const char *placeholder, int editable);
/// Whether those words are on screen now.
int polyvibe_composer_shows_placeholder(void *widget);

typedef void (*PolyvibeEditorHeight)(void *context, int height);
/// Tells the height the text of a field needs, once drawn, when the text or the width changes, and
/// keeps the caret in sight. `release` is called with the field's end.
void polyvibe_editor_follow(void *widget, PolyvibeEditorHeight told, void *context,
                            void (*release)(void *context));
/// Once a text in its scrolled window: the room it scrolls in is always the one it has. GTK leaves it
/// as it was when the text changes size while it is scrolling.
void polyvibe_text_keeps_page(void *widget);
/// The signal of a text that settles: it has another width, and is not drawn yet.
#define POLYVIBE_TEXT_WIDENS "polyvibe-widens"
/// A text shorter than its page, never scrolled, is whole from its first frame on.
void polyvibe_text_settles(void *widget);
/// The scrolled window a field is in: it goes up and down only, and Tab does not stop at it.
void polyvibe_editor_slot(void *widget);
/// Whether the caret is in the part of the field on screen.
int polyvibe_editor_shows_caret(void *widget);

void polyvibe_text_backdrop(void *view, const char *color, const char *image, const char *veil);

typedef void (*PolyvibeRelease)(void *context);
/// Whether the key was used: the widget does not see it then. `modifiers` are those of a shortcut.
typedef int (*PolyvibeKeyHandler)(void *context, unsigned int key, unsigned int modifiers);
/// The files dropped, by path: whether they were taken.
typedef int (*PolyvibeFilesHandler)(void *context, const char *const *paths, unsigned long count,
                                    double x, double y);
/// Gives the keys pressed in `widget` to `key` before the widget, except while an input method
/// composes. `release` frees `context` with the widget.
/// `after_content`: only the keys nothing inside the widget took.
void polyvibe_keys_connect(void *widget, int after_content, PolyvibeKeyHandler key, void *context,
                           PolyvibeRelease release);
void polyvibe_files_connect(void *widget, PolyvibeFilesHandler files, void *context,
                            PolyvibeRelease release);

/// The main button of the pointer over a widget, which still gets every event.
enum {
  PolyvibePointerPressed,
  PolyvibePointerMoved,
  PolyvibePointerReleased,
  PolyvibePointerDoubleClicked,
  PolyvibePointerCancelled,
};
/// `x` in the window's coordinates.
typedef void (*PolyvibePointerHandler)(void *context, int kind, double x);
void polyvibe_pointer_connect(void *widget, PolyvibePointerHandler handler, void *context,
                              PolyvibeRelease release);

/// Tells `moved` that the user goes elsewhere in `window` by hand (#960): a press of the pointer, Tab,
/// a function key or a shortcut, before what it does. The event goes on to its widget.
typedef void (*PolyvibeMovesHandler)(void *context);
void polyvibe_moves_connect(void *window, PolyvibeMovesHandler moved, void *context,
                            PolyvibeRelease release);

/// Whether a window of the application other than `except` has the keyboard, at first and at each
/// change (#497).
typedef void (*PolyvibeActivity)(void *context, int active);
void polyvibe_activity_observe(PolyvibeActivity changed, void *context);
/// The floating panel (#497): a window that does not count as the application being in front, that
/// X11 opens above the others without giving it the keyboard. Whether it can be so: false under
/// Wayland, where the window is an ordinary one.
int polyvibe_panel_prepare(void *window);
void polyvibe_panel_show(void *window);
/// It comes back where it was.
void polyvibe_panel_hide(void *window);

/// Runs Swift's main actor as soon as it has something to do, from GTK's main loop (#497). Once.
void polyvibe_main_queue_serve(void);

/// No tooltip once the pointer has left the application's windows (#928). Once.
void polyvibe_tooltips_follow_pointer(void);

#endif
