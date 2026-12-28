// The sidebar's list on Linux (#494): a `GtkListView` in the `navigation-sidebar` style, over a
// `GtkStringList` of the lines' identifiers and a `GtkMultiSelection`. Its widgets are passed as
// opaque pointers: GTK's types are SwiftCrossUI's module's to Swift, not this one's.
#ifndef C_SIDEBAR_GTK_H
#define C_SIDEBAR_GTK_H

#include <stddef.h>

/// What a line is.
enum {
  POLYVIBE_SIDEBAR_SESSION = 0,
  POLYVIBE_SIDEBAR_GROUP = 1,
  POLYVIBE_SIDEBAR_FOLD = 2,
};

/// The colour of a line's state, after its words.
enum {
  POLYVIBE_SIDEBAR_TONE_SECONDARY = 0,
  POLYVIBE_SIDEBAR_TONE_ACTIVE = 1,
  POLYVIBE_SIDEBAR_TONE_ATTENTION = 2,
  POLYVIBE_SIDEBAR_TONE_ERROR = 3,
};

/// The keys the list leaves to Swift.
enum {
  POLYVIBE_SIDEBAR_KEY_RENAME = 0,
  POLYVIBE_SIDEBAR_KEY_COLLAPSE = 1,
  POLYVIBE_SIDEBAR_KEY_MOVE_UP = 2,
  POLYVIBE_SIDEBAR_KEY_MOVE_DOWN = 3,
};

/// An entry of a context menu, in order; a submenu's entries sit between its start and its end.
enum {
  POLYVIBE_MENU_ACTION = 0,
  POLYVIBE_MENU_TOGGLE = 1,
  POLYVIBE_MENU_SEPARATOR = 2,
  POLYVIBE_MENU_SUBMENU_START = 3,
  POLYVIBE_MENU_SUBMENU_END = 4,
};

typedef struct PolyvibeMenuEntry {
  const char *title;
  int kind;
  int enabled;
  int on;
  int identifier;
} PolyvibeMenuEntry;

typedef struct PolyvibeSidebarCallbacks {
  void *context;
  /// The lines selected, after a click, a key or Ctrl+A.
  void (*selection_changed)(void *context, const char *const *tokens, size_t count,
                            int by_keyboard);
  /// Return, a double click, or a click on a header or a fold.
  void (*activated)(void *context, const char *token);
  /// A click on the count of a coordinator's children (#914).
  void (*children_toggled)(void *context, const char *token);
  /// Left (`shown` 0) or Right on the row of `token`; 0 when it has no children to fold.
  int (*show_children)(void *context, const char *token, int shown);
  /// A right click at (x, y) on `token`; or Shift+F10 or the menu key (`by_keyboard`), on the
  /// row that has the focus (NULL: none has it).
  void (*menu_requested)(void *context, const char *token, double x, double y, int by_keyboard);
  /// One of `POLYVIBE_SIDEBAR_KEY_…`.
  void (*key)(void *context, int key);
  /// The entry of the menu shown last that was chosen.
  void (*menu_chosen)(void *context, int identifier);
  /// Whether the row of `token` can be picked up, and dropped on the upper or the lower half
  /// (`after`) of the row of `target`; then the drop itself.
  int (*can_drag)(void *context, const char *token);
  int (*can_drop)(void *context, const char *token, const char *target, int after);
  void (*dropped)(void *context, const char *token, const char *target, int after);
} PolyvibeSidebarCallbacks;

/// A new list, held for the life of the process.
void *polyvibe_sidebar_new(const char *accessible_name, PolyvibeSidebarCallbacks callbacks);

/// The list's widget, a `GtkScrolledWindow *`.
void *polyvibe_sidebar_widget(void *sidebar);

/// What a line shows. `symbol` is an icon of the theme, drawn in the badge in place of `monogram`.
/// A line drawn on screen is drawn again.
void polyvibe_sidebar_set_row(void *sidebar, const char *token, int kind, const char *title,
                              const char *detail, const char *status, int tone, int attention,
                              const char *color_hex, const char *monogram, const char *symbol,
                              const char *icon, const char *trailing,
                              int indent, int expanded, const char *accessible);

/// What the line of a coordinator, set just before, says of its children (#914): `words`, NULL for any
/// other line; `action` is what a click on them does, NULL when there is nothing to fold. `icon` and
/// `arrow` are icons of the theme.
void polyvibe_sidebar_set_children(void *sidebar, const char *token, const char *words,
                                   const char *action, const char *tooltip, int attention,
                                   int expanded, const char *icon, const char *arrow);

/// The middle of what folds the children of `token`, in the coordinates of the list's widget; 0 when it
/// is not on screen.
int polyvibe_sidebar_children_point(void *sidebar, const char *token, double *x, double *y);

/// The lines, in order: those that stayed in place keep their widgets.
void polyvibe_sidebar_set_tokens(void *sidebar, const char *const *tokens, size_t count);

/// The lines selected, as the model has them; scrolled to when they change.
void polyvibe_sidebar_set_selection(void *sidebar, const char *const *tokens, size_t count);

/// Where the row of `token` is, in the coordinates of the list's widget; 0 when it is not on screen.
int polyvibe_sidebar_row_bounds(void *sidebar, const char *token, double *x, double *y,
                                double *width, double *height);

/// A menu at (x, y) in the list's coordinates; under the row of `at_row` when it is not NULL.
void polyvibe_sidebar_show_menu(void *sidebar, const PolyvibeMenuEntry *entries, size_t count,
                                double x, double y, const char *at_row);

/// A menu over a widget, made for this opening alone. `chosen` is told the entry pressed; `closed` is
/// called once, last, when the menu closes, its widget is hidden or goes. Returns the menu, for
/// `polyvibe_menu_close`: valid until `closed` is called.
void *polyvibe_menu_show(void *widget, const PolyvibeMenuEntry *entries, size_t count,
                         void (*chosen)(void *context, int identifier),
                         void (*closed)(void *context), void *context);
void polyvibe_menu_close(void *menu);

/// Paints a label or an image as the badge of a session of that colour, `#RRGGBB`.
void polyvibe_sidebar_paint_badge(void *widget, const char *color_hex);

/// A question over a window: a title, a message, two or three answers, and a box to keep the
/// answer when `check` is not NULL. `answered` is called once, unless `polyvibe_question_close`
/// takes the question away first; `release` frees `context` in both cases.
void *polyvibe_question_show(void *window, const char *title, const char *message,
                             const char *const *answers, size_t count, int default_answer,
                             int cancel_answer, const char *check,
                             void (*answered)(void *context, int answer, int checked),
                             void *context, void (*release)(void *context));
void polyvibe_question_close(void *question);

#endif
