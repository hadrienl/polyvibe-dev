// The sidebar's list on Linux (#494). GTK 4 virtualises a `GtkListView`: only the rows on screen
// have widgets, bound and unbound as the list scrolls, so five hundred sessions cost what a screen
// of them costs. Swift gives each line's words once (`set_row`), then the order (`set_tokens`),
// which is spliced where it changed: the rows that stayed keep their widgets, the selection and
// the focus.
#include "CSidebarGtk.h"

#include <gtk/gtk.h>
#include <string.h>

typedef struct {
  int kind;
  char *title;
  char *detail;
  char *status;
  int tone;
  int attention;
  char *color;
  char *icon;
  char *monogram;
  char *symbol;
  char *trailing;
  int indent;
  int expanded;
  char *accessible;
  // A coordinator's children (#914): NULL words for any other line, NULL action without a child.
  char *children;
  char *children_action;
  char *children_tooltip;
  int children_attention;
  int children_expanded;
  char *children_icon;
  char *children_arrow;
} Row;

static void row_free(gpointer data) {
  Row *row = data;
  g_free(row->title);
  g_free(row->detail);
  g_free(row->status);
  g_free(row->color);
  g_free(row->icon);
  g_free(row->monogram);
  g_free(row->symbol);
  g_free(row->trailing);
  g_free(row->accessible);
  g_free(row->children);
  g_free(row->children_action);
  g_free(row->children_tooltip);
  g_free(row->children_icon);
  g_free(row->children_arrow);
  g_free(row);
}

typedef struct {
  GtkWidget *box;
  GtkWidget *scrolled;
  GtkWidget *view;
  GtkStringList *strings;
  GtkSelectionModel *selection;
  GtkWidget *popover;
  // What had the keyboard as the menu opened, while it is there.
  GtkWidget *keyboard;
  // Token → Row, as Swift last gave it.
  GHashTable *rows;
  // Token → the row widget it is bound to, while it is on screen.
  GHashTable *bound;
  // The tokens selected, as Swift last had them: the list scrolls to them when they change, not
  // when a splice put them back.
  GHashTable *selected;
  PolyvibeSidebarCallbacks callbacks;
  // The list is being changed from Swift: what it says of it is not the user's.
  gboolean applying;
  gboolean by_keyboard;
  // The line being dragged, and the row the drop is marked on.
  char *dragged;
  GtkWidget *marked;
  // The line whose count of children is being clicked.
  char *folding;
} Sidebar;

static const char *TOKEN_KEY = "polyvibe-token";
static const char *ITEM_KEY = "polyvibe-item";

static GtkWidget *child(GtkWidget *row, const char *name) {
  return g_object_get_data(G_OBJECT(row), name);
}

static GtkWidget *new_label(void) {
  GtkWidget *label = gtk_label_new(NULL);
  gtk_label_set_xalign(GTK_LABEL(label), 0);
  gtk_label_set_ellipsize(GTK_LABEL(label), PANGO_ELLIPSIZE_END);
  return label;
}

static const char *CHILDREN_CLASS = "polyvibe-children";

/// Pressed by a screen reader: a click is taken by the list, before the row is selected.
static void on_children_clicked(GtkButton *button, gpointer data) {
  Sidebar *sidebar = data;
  GtkWidget *row = GTK_WIDGET(button);
  const char *token = NULL;
  while (row != NULL && token == NULL) {
    token = g_object_get_data(G_OBJECT(row), TOKEN_KEY);
    row = gtk_widget_get_parent(row);
  }
  if (token != NULL) sidebar->callbacks.children_toggled(sidebar->callbacks.context, token);
}

/// Under a coordinator's state, how many children it has and what folds them away: the Mac's
/// capsule (#387); a plain text while it has none.
static void add_children(Sidebar *sidebar, GtkWidget *row, GtkWidget *texts) {
  GtkWidget *button = gtk_button_new();
  GtkWidget *content = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 5);
  GtkWidget *icon = gtk_image_new();
  gtk_image_set_pixel_size(GTK_IMAGE(icon), 12);
  GtkWidget *words = new_label();
  gtk_widget_add_css_class(words, "caption");
  GtkWidget *arrow = gtk_image_new();
  gtk_image_set_pixel_size(GTK_IMAGE(arrow), 12);
  gtk_box_append(GTK_BOX(content), icon);
  gtk_box_append(GTK_BOX(content), words);
  gtk_box_append(GTK_BOX(content), arrow);
  gtk_button_set_child(GTK_BUTTON(button), content);
  gtk_widget_add_css_class(button, CHILDREN_CLASS);
  gtk_widget_set_halign(button, GTK_ALIGN_START);
  // The keyboard stays on the rows, whose Left and Right do the same.
  gtk_widget_set_focus_on_click(button, FALSE);
  gtk_widget_set_focusable(button, FALSE);
  gtk_widget_set_visible(button, FALSE);
  g_signal_connect(button, "clicked", G_CALLBACK(on_children_clicked), sidebar);
  gtk_box_append(GTK_BOX(texts), button);
  GtkWidget *note = new_label();
  gtk_widget_add_css_class(note, "caption");
  gtk_widget_set_visible(note, FALSE);
  gtk_box_append(GTK_BOX(texts), note);
  g_object_set_data(G_OBJECT(row), "children", button);
  g_object_set_data(G_OBJECT(row), "children-icon", icon);
  g_object_set_data(G_OBJECT(row), "children-words", words);
  g_object_set_data(G_OBJECT(row), "children-arrow", arrow);
  g_object_set_data(G_OBJECT(row), "children-note", note);
}

static void apply_children(GtkWidget *row, const Row *line) {
  GtkWidget *button = child(row, "children");
  GtkWidget *note = child(row, "children-note");
  gboolean shown = line != NULL && line->children != NULL;
  gboolean folds = shown && line->children_action != NULL;
  gtk_widget_set_visible(button, folds);
  gtk_widget_set_visible(note, shown && !folds);
  if (!shown) return;
  GtkWidget *words = folds ? child(row, "children-words") : note;
  gtk_label_set_text(GTK_LABEL(words), line->children);
  gtk_widget_remove_css_class(words, "warning");
  gtk_widget_remove_css_class(words, "dim-label");
  gtk_widget_add_css_class(words, line->children_attention ? "warning" : "dim-label");
  if (line->children_attention) {
    char *markup = g_markup_printf_escaped("<b>%s</b>", line->children);
    gtk_label_set_markup(GTK_LABEL(words), markup);
    g_free(markup);
  }
  const char *tooltip = line->children_tooltip;
  gtk_widget_set_tooltip_text(folds ? button : note,
                              tooltip != NULL && tooltip[0] != '\0' ? tooltip : NULL);
  if (!folds) return;
  gtk_image_set_from_icon_name(GTK_IMAGE(child(row, "children-icon")), line->children_icon);
  gtk_image_set_from_icon_name(GTK_IMAGE(child(row, "children-arrow")), line->children_arrow);
  gtk_accessible_update_property(GTK_ACCESSIBLE(button), GTK_ACCESSIBLE_PROPERTY_LABEL,
                                 line->children_action, GTK_ACCESSIBLE_PROPERTY_DESCRIPTION,
                                 line->children, -1);
  gtk_accessible_update_state(GTK_ACCESSIBLE(button), GTK_ACCESSIBLE_STATE_EXPANDED,
                              line->children_expanded ? 1 : 0, -1);
}

static void on_setup(GtkSignalListItemFactory *factory, GObject *object, gpointer data) {
  (void)factory;
  GtkWidget *row = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 10);
  GtkWidget *badge = gtk_label_new(NULL);
  gtk_widget_set_valign(badge, GTK_ALIGN_CENTER);
  GtkWidget *texts = gtk_box_new(GTK_ORIENTATION_VERTICAL, 1);
  gtk_widget_set_valign(texts, GTK_ALIGN_CENTER);
  gtk_widget_set_hexpand(texts, TRUE);
  GtkWidget *title = new_label();
  GtkWidget *detail = new_label();
  gtk_widget_add_css_class(detail, "dim-label");
  gtk_widget_add_css_class(detail, "caption");
  GtkWidget *status = new_label();
  gtk_widget_add_css_class(status, "caption");
  GtkWidget *trailing = gtk_label_new(NULL);
  gtk_widget_add_css_class(trailing, "dim-label");
  gtk_widget_add_css_class(trailing, "caption");
  gtk_widget_set_valign(trailing, GTK_ALIGN_CENTER);
  // The state, then the agent, on one line under the name.
  GtkWidget *words = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4);
  gtk_label_set_ellipsize(GTK_LABEL(status), PANGO_ELLIPSIZE_NONE);
  gtk_box_append(GTK_BOX(words), status);
  gtk_box_append(GTK_BOX(words), detail);
  gtk_box_append(GTK_BOX(texts), title);
  gtk_box_append(GTK_BOX(texts), words);
  g_object_set_data(G_OBJECT(row), "words", words);
  add_children(data, row, texts);
  GtkWidget *image = gtk_image_new();
  gtk_image_set_pixel_size(GTK_IMAGE(image), 32);
  gtk_box_append(GTK_BOX(row), image);
  g_object_set_data(G_OBJECT(row), "image", image);
  GtkWidget *symbol = gtk_image_new();
  gtk_image_set_pixel_size(GTK_IMAGE(symbol), 16);
  gtk_widget_set_valign(symbol, GTK_ALIGN_CENTER);
  gtk_box_append(GTK_BOX(row), symbol);
  g_object_set_data(G_OBJECT(row), "symbol", symbol);
  gtk_box_append(GTK_BOX(row), badge);
  gtk_box_append(GTK_BOX(row), texts);
  gtk_box_append(GTK_BOX(row), trailing);
  g_object_set_data(G_OBJECT(row), "badge", badge);
  g_object_set_data(G_OBJECT(row), "title", title);
  g_object_set_data(G_OBJECT(row), "detail", detail);
  g_object_set_data(G_OBJECT(row), "status", status);
  g_object_set_data(G_OBJECT(row), "trailing", trailing);
  gtk_list_item_set_child(GTK_LIST_ITEM(object), row);
}

/// "#RRGGBB", or a grey for anything else: Pango refuses the whole markup for a bad colour.
static const char *checked_color(const char *color) {
  if (color == NULL || strlen(color) != 7 || color[0] != '#') return "#8E8E93";
  for (int index = 1; index < 7; index++) {
    if (!g_ascii_isxdigit(color[index])) return "#8E8E93";
  }
  return color;
}

/// The class that paints a badge in a session's colour. GTK takes a colour from a sheet only: each
/// one met gets a rule of its own, for the life of the process — a few dozen at most.
static const char *badge_class(const char *color) {
  static GHashTable *classes = NULL;
  if (classes == NULL) classes = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
  const char *checked = checked_color(color);
  const char *known = g_hash_table_lookup(classes, checked);
  if (known != NULL) return known;
  char *name = g_strconcat("polyvibe-badge-", checked + 1, NULL);
  char *sheet = g_strdup_printf(".%s { background-color: %s; }", name, checked);
  GtkCssProvider *provider = gtk_css_provider_new();
  gtk_css_provider_load_from_string(provider, sheet);
  gtk_style_context_add_provider_for_display(gdk_display_get_default(),
                                             GTK_STYLE_PROVIDER(provider),
                                             GTK_STYLE_PROVIDER_PRIORITY_APPLICATION + 1);
  g_object_unref(provider);
  g_free(sheet);
  g_hash_table_insert(classes, g_strdup(checked), name);
  return name;
}

static void clear_badge(GtkWidget *badge) {
  char **classes = gtk_widget_get_css_classes(badge);
  for (char **name = classes; *name != NULL; name++) {
    if (g_str_has_prefix(*name, "polyvibe-badge")) gtk_widget_remove_css_class(badge, *name);
  }
  g_strfreev(classes);
}

void polyvibe_sidebar_paint_badge(void *widget, const char *color_hex) {
  clear_badge(widget);
  gtk_widget_add_css_class(widget, "polyvibe-badge");
  gtk_widget_add_css_class(widget, badge_class(color_hex));
}

static void set_text(GtkWidget *label, const char *text) {
  gboolean shown = text != NULL && text[0] != '\0';
  gtk_label_set_text(GTK_LABEL(label), shown ? text : "");
  gtk_widget_set_visible(label, shown);
}

static void apply(GtkListItem *item, GtkWidget *row, const Row *line) {
  GtkWidget *image = child(row, "image");
  gboolean has_image = line && line->icon && g_file_test(line->icon, G_FILE_TEST_IS_REGULAR);
  gtk_widget_remove_css_class(row, "polyvibe-drop-before");
  gtk_widget_remove_css_class(row, "polyvibe-drop-after");
  gtk_widget_set_visible(image, has_image);
  if (has_image) {
    // A session's as large as its badge would be, a project's beside its title.
    gtk_image_set_pixel_size(GTK_IMAGE(image), line->kind == POLYVIBE_SIDEBAR_SESSION ? 32 : 20);
    gtk_image_set_from_file(GTK_IMAGE(image), line->icon);
  }
  GtkWidget *badge = child(row, "badge");
  GtkWidget *symbol = child(row, "symbol");
  gtk_widget_set_visible(symbol, FALSE);
  GtkWidget *title = child(row, "title");
  GtkWidget *detail = child(row, "detail");
  GtkWidget *status = child(row, "status");
  GtkWidget *trailing = child(row, "trailing");
  apply_children(row, line);
  if (line == NULL) {
    gtk_list_item_set_selectable(item, FALSE);
    set_text(title, "");
    set_text(detail, NULL);
    set_text(status, NULL);
    set_text(trailing, NULL);
    gtk_widget_set_visible(badge, FALSE);
    return;
  }
  gtk_list_item_set_selectable(item, line->kind == POLYVIBE_SIDEBAR_SESSION);
  gtk_list_item_set_activatable(item, TRUE);
#if GTK_CHECK_VERSION(4, 12, 0)
  gtk_list_item_set_accessible_label(item, line->accessible ? line->accessible : "");
#endif
  gtk_widget_set_margin_start(row, line->indent * 14);
  clear_badge(badge);
  gtk_widget_remove_css_class(title, "heading");
  gtk_widget_remove_css_class(title, "dim-label");
  switch (line->kind) {
    case POLYVIBE_SIDEBAR_SESSION:
      if (line->symbol != NULL && !has_image) {
        gtk_image_set_from_icon_name(GTK_IMAGE(symbol), line->symbol);
        clear_badge(symbol);
        gtk_widget_add_css_class(symbol, "polyvibe-badge");
        gtk_widget_add_css_class(symbol, badge_class(line->color));
        gtk_widget_set_visible(symbol, TRUE);
      }
      gtk_label_set_text(GTK_LABEL(badge), line->monogram ? line->monogram : "");
      gtk_widget_add_css_class(badge, "polyvibe-badge");
      gtk_widget_add_css_class(badge, badge_class(line->color));
      gtk_widget_set_visible(badge, !has_image && line->symbol == NULL);
      break;
    case POLYVIBE_SIDEBAR_GROUP:
      // The project's icon, beside the mark that says whether the group is unfolded.
      gtk_label_set_text(GTK_LABEL(badge), line->expanded ? "▾" : "▸");
      gtk_widget_set_visible(badge, TRUE);
      gtk_widget_add_css_class(title, "heading");
      break;
    default:
      gtk_widget_set_visible(badge, FALSE);
      gtk_widget_add_css_class(title, "dim-label");
      break;
  }
  set_text(title, line->title);
  // "Working · Claude Code", as the header of the session has it.
  gboolean both = line->status != NULL && line->status[0] != '\0' && line->detail != NULL &&
                  line->detail[0] != '\0';
  char *agent = both ? g_strconcat("\u00B7 ", line->detail, NULL) : NULL;
  set_text(detail, both ? agent : line->detail);
  g_free(agent);
  set_text(status, line->status);
  gtk_widget_remove_css_class(status, "accent");
  gtk_widget_remove_css_class(status, "warning");
  gtk_widget_remove_css_class(status, "error");
  gtk_widget_remove_css_class(status, "dim-label");
  switch (line->tone) {
    case POLYVIBE_SIDEBAR_TONE_ACTIVE: gtk_widget_add_css_class(status, "accent"); break;
    case POLYVIBE_SIDEBAR_TONE_ATTENTION: gtk_widget_add_css_class(status, "warning"); break;
    case POLYVIBE_SIDEBAR_TONE_ERROR: gtk_widget_add_css_class(status, "error"); break;
    default: gtk_widget_add_css_class(status, "dim-label"); break;
  }
  // What waits for the user is set apart by more than its colour.
  if (line->attention && line->status != NULL && line->status[0] != '\0') {
    char *markup = g_markup_printf_escaped("<b>%s</b>", line->status);
    gtk_label_set_markup(GTK_LABEL(status), markup);
    g_free(markup);
  }
  set_text(trailing, line->trailing);
  gtk_widget_set_visible(child(row, "words"),
                         gtk_widget_get_visible(status) || gtk_widget_get_visible(detail));
}

static void on_bind(GtkSignalListItemFactory *factory, GObject *object, gpointer data) {
  (void)factory;
  Sidebar *sidebar = data;
  GtkListItem *item = GTK_LIST_ITEM(object);
  GtkWidget *row = gtk_list_item_get_child(item);
  const char *token = gtk_string_object_get_string(GTK_STRING_OBJECT(gtk_list_item_get_item(item)));
  g_object_set_data_full(G_OBJECT(row), TOKEN_KEY, g_strdup(token), g_free);
  g_object_set_data(G_OBJECT(row), ITEM_KEY, item);
  g_hash_table_replace(sidebar->bound, g_strdup(token), row);
  apply(item, row, g_hash_table_lookup(sidebar->rows, token));
}

static void on_unbind(GtkSignalListItemFactory *factory, GObject *object, gpointer data) {
  (void)factory;
  Sidebar *sidebar = data;
  GtkWidget *row = gtk_list_item_get_child(GTK_LIST_ITEM(object));
  const char *token = g_object_get_data(G_OBJECT(row), TOKEN_KEY);
  if (token != NULL && g_hash_table_lookup(sidebar->bound, token) == row) {
    g_hash_table_remove(sidebar->bound, token);
  }
}

/// Keeps the tokens selected, copied.
static void remember_selection(Sidebar *sidebar, const char *const *tokens, size_t count) {
  g_hash_table_remove_all(sidebar->selected);
  for (size_t index = 0; index < count; index++) {
    g_hash_table_add(sidebar->selected, g_strdup(tokens[index]));
  }
}

static void on_selection_changed(GtkSelectionModel *model, guint position, guint n_items,
                                 gpointer data) {
  (void)position;
  (void)n_items;
  Sidebar *sidebar = data;
  if (sidebar->applying || sidebar->callbacks.selection_changed == NULL) return;
  GtkBitset *set = gtk_selection_model_get_selection(model);
  guint64 size = gtk_bitset_get_size(set);
  const char **tokens = g_new0(const char *, size + 1);
  size_t count = 0;
  GtkBitsetIter iter;
  guint value;
  if (gtk_bitset_iter_init_first(&iter, set, &value)) {
    do {
      tokens[count++] = gtk_string_list_get_string(sidebar->strings, value);
    } while (gtk_bitset_iter_next(&iter, &value));
  }
  remember_selection(sidebar, tokens, count);
  sidebar->callbacks.selection_changed(sidebar->callbacks.context, tokens, count,
                                       sidebar->by_keyboard);
  g_free(tokens);
  gtk_bitset_unref(set);
}

static void on_activate(GtkListView *view, guint position, gpointer data) {
  (void)view;
  Sidebar *sidebar = data;
  const char *token = gtk_string_list_get_string(sidebar->strings, position);
  if (token != NULL && sidebar->callbacks.activated != NULL) {
    sidebar->callbacks.activated(sidebar->callbacks.context, token);
  }
}

/// The token of the row that has the focus, and its position; NULL when none has it.
static const char *focused_token(Sidebar *sidebar, guint *position) {
  GtkRoot *root = gtk_widget_get_root(sidebar->view);
  GtkWidget *focus = root != NULL ? gtk_root_get_focus(root) : NULL;
  if (focus == NULL) return NULL;
  GHashTableIter iter;
  gpointer key, value;
  g_hash_table_iter_init(&iter, sidebar->bound);
  while (g_hash_table_iter_next(&iter, &key, &value)) {
    GtkWidget *cell = gtk_widget_get_parent(value);
    if (cell == NULL || (focus != cell && !gtk_widget_is_ancestor(focus, cell))) continue;
    if (position != NULL) {
      *position = gtk_list_item_get_position(g_object_get_data(G_OBJECT(value), ITEM_KEY));
    }
    return key;
  }
  return NULL;
}

static gboolean on_key(GtkEventControllerKey *controller, guint keyval, guint keycode,
                       GdkModifierType state, gpointer data) {
  (void)controller;
  (void)keycode;
  Sidebar *sidebar = data;
  void *context = sidebar->callbacks.context;
  GdkModifierType modifiers =
      state & (GDK_CONTROL_MASK | GDK_SHIFT_MASK | GDK_ALT_MASK | GDK_SUPER_MASK);
  if (keyval == GDK_KEY_F2 && modifiers == 0) {
    sidebar->callbacks.key(context, POLYVIBE_SIDEBAR_KEY_RENAME);
    return TRUE;
  }
  if (keyval == GDK_KEY_Escape && modifiers == 0) {
    sidebar->callbacks.key(context, POLYVIBE_SIDEBAR_KEY_COLLAPSE);
    return TRUE;
  }
  if ((keyval == GDK_KEY_F10 && modifiers == GDK_SHIFT_MASK) || keyval == GDK_KEY_Menu) {
    sidebar->callbacks.menu_requested(context, focused_token(sidebar, NULL), 0, 0, 1);
    return TRUE;
  }
  // As in a tree of GTK: towards the start folds a coordinator's children, the other way shows them.
  if (modifiers == 0 && (keyval == GDK_KEY_Left || keyval == GDK_KEY_Right)) {
    gboolean mirrored = gtk_widget_get_direction(sidebar->view) == GTK_TEXT_DIR_RTL;
    const char *token = focused_token(sidebar, NULL);
    if (token != NULL &&
        sidebar->callbacks.show_children(context, token, (keyval == GDK_KEY_Right) != mirrored)) {
      return TRUE;
    }
  }
  if (modifiers == (GDK_CONTROL_MASK | GDK_SHIFT_MASK)) {
    if (keyval == GDK_KEY_Page_Up || keyval == GDK_KEY_KP_Page_Up) {
      sidebar->callbacks.key(context, POLYVIBE_SIDEBAR_KEY_MOVE_UP);
      return TRUE;
    }
    if (keyval == GDK_KEY_Page_Down || keyval == GDK_KEY_KP_Page_Down) {
      sidebar->callbacks.key(context, POLYVIBE_SIDEBAR_KEY_MOVE_DOWN);
      return TRUE;
    }
  }
  sidebar->by_keyboard = TRUE;
  return FALSE;
}

/// The row widget under (x, y), in the list's coordinates.
static GtkWidget *row_at(Sidebar *sidebar, double x, double y) {
  GtkWidget *widget = gtk_widget_pick(sidebar->view, x, y, GTK_PICK_DEFAULT);
  while (widget != NULL && widget != sidebar->view) {
    if (g_object_get_data(G_OBJECT(widget), TOKEN_KEY) != NULL) return widget;
    widget = gtk_widget_get_parent(widget);
  }
  return NULL;
}

/// Whether what folds a coordinator's children is under (x, y), in the list's coordinates.
static gboolean children_at(Sidebar *sidebar, double x, double y) {
  GtkWidget *widget = gtk_widget_pick(sidebar->view, x, y, GTK_PICK_DEFAULT);
  while (widget != NULL && widget != sidebar->view) {
    if (gtk_widget_has_css_class(widget, CHILDREN_CLASS)) return TRUE;
    widget = gtk_widget_get_parent(widget);
  }
  return FALSE;
}

static void on_pressed(GtkGestureClick *gesture, int presses, double x, double y, gpointer data) {
  Sidebar *sidebar = data;
  sidebar->by_keyboard = FALSE;
  g_clear_pointer(&sidebar->folding, g_free);
  GtkWidget *row = row_at(sidebar, x, y);
  if (row == NULL) return;
  const char *token = g_object_get_data(G_OBJECT(row), TOKEN_KEY);
  guint button = gtk_gesture_single_get_current_button(GTK_GESTURE_SINGLE(gesture));
  if (button == GDK_BUTTON_SECONDARY) {
    gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_CLAIMED);
    sidebar->callbacks.menu_requested(sidebar->callbacks.context, token, x, y, 0);
    return;
  }
  if (button == GDK_BUTTON_PRIMARY && children_at(sidebar, x, y)) {
    // Taken before the row: it is neither selected, nor opened by a second click, nor dragged.
    gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_CLAIMED);
    sidebar->folding = g_strdup(token);
  }
  (void)presses;
}

/// A header or a fold is not selected: a click folds or unfolds it, once released — a press that
/// becomes a drag never gets here.
static void on_released(GtkGestureClick *gesture, int presses, double x, double y, gpointer data) {
  Sidebar *sidebar = data;
  GtkWidget *row = row_at(sidebar, x, y);
  char *folding = g_steal_pointer(&sidebar->folding);
  if (folding != NULL) {
    if (row != NULL && children_at(sidebar, x, y) &&
        g_strcmp0(folding, g_object_get_data(G_OBJECT(row), TOKEN_KEY)) == 0) {
      sidebar->callbacks.children_toggled(sidebar->callbacks.context, folding);
    }
    g_free(folding);
    return;
  }
  if (row == NULL || sidebar->dragged != NULL || presses != 1 ||
      gtk_gesture_single_get_current_button(GTK_GESTURE_SINGLE(gesture)) != GDK_BUTTON_PRIMARY) {
    return;
  }
  const char *token = g_object_get_data(G_OBJECT(row), TOKEN_KEY);
  Row *line = g_hash_table_lookup(sidebar->rows, token);
  if (line != NULL && line->kind != POLYVIBE_SIDEBAR_SESSION) {
    sidebar->callbacks.activated(sidebar->callbacks.context, token);
  }
}

// Arranging the rows by dragging one (#44). Swift says what can be picked up and where it can go.

static void mark_drop(Sidebar *sidebar, GtkWidget *row, gboolean after) {
  if (sidebar->marked != NULL) {
    gtk_widget_remove_css_class(sidebar->marked, "polyvibe-drop-before");
    gtk_widget_remove_css_class(sidebar->marked, "polyvibe-drop-after");
    g_object_remove_weak_pointer(G_OBJECT(sidebar->marked), (gpointer *)&sidebar->marked);
  }
  sidebar->marked = row;
  if (row == NULL) return;
  g_object_add_weak_pointer(G_OBJECT(row), (gpointer *)&sidebar->marked);
  gtk_widget_add_css_class(row, after ? "polyvibe-drop-after" : "polyvibe-drop-before");
}

/// A type of our own, not a string: a text field or another application would take one.
static gpointer copy_row(gpointer row) { return g_strdup(row); }

static GType row_type(void) {
  static GType type = 0;
  if (type == 0) type = g_boxed_type_register_static("PolyvibeSidebarRow", copy_row, g_free);
  return type;
}

static GdkContentProvider *on_drag_prepare(GtkDragSource *source, double x, double y,
                                           gpointer data) {
  (void)source;
  Sidebar *sidebar = data;
  GtkWidget *row = row_at(sidebar, x, y);
  if (row == NULL || sidebar->callbacks.can_drag == NULL) return NULL;
  const char *token = g_object_get_data(G_OBJECT(row), TOKEN_KEY);
  if (!sidebar->callbacks.can_drag(sidebar->callbacks.context, token)) return NULL;
  g_free(sidebar->dragged);
  sidebar->dragged = g_strdup(token);
  return gdk_content_provider_new_typed(row_type(), token);
}

static void on_drag_begin(GtkDragSource *source, GdkDrag *drag, gpointer data) {
  (void)drag;
  Sidebar *sidebar = data;
  GtkWidget *row =
      sidebar->dragged ? g_hash_table_lookup(sidebar->bound, sidebar->dragged) : NULL;
  if (row == NULL) return;
  GdkPaintable *paintable = gtk_widget_paintable_new(row);
  gtk_drag_source_set_icon(source, paintable, 0, 0);
  g_object_unref(paintable);
}

static void end_drag(Sidebar *sidebar) {
  mark_drop(sidebar, NULL, FALSE);
  g_clear_pointer(&sidebar->dragged, g_free);
}

static void on_drag_end(GtkDragSource *source, GdkDrag *drag, gboolean delete_data, gpointer data) {
  (void)source;
  (void)drag;
  (void)delete_data;
  end_drag(data);
}

/// The row a drop at (x, y) goes to, and on which of its halves; NULL where it cannot.
static GtkWidget *drop_row(Sidebar *sidebar, double x, double y, gboolean *after) {
  if (sidebar->dragged == NULL) return NULL;
  GtkWidget *row = row_at(sidebar, x, y);
  graphene_rect_t bounds;
  if (row == NULL || !gtk_widget_compute_bounds(row, sidebar->view, &bounds)) return NULL;
  *after = y > bounds.origin.y + bounds.size.height / 2;
  const char *target = g_object_get_data(G_OBJECT(row), TOKEN_KEY);
  return sidebar->callbacks.can_drop(sidebar->callbacks.context, sidebar->dragged, target, *after)
             ? row
             : NULL;
}

static GdkDragAction on_drop_motion(GtkDropTarget *target, double x, double y, gpointer data) {
  (void)target;
  Sidebar *sidebar = data;
  gboolean after = FALSE;
  GtkWidget *row = drop_row(sidebar, x, y, &after);
  mark_drop(sidebar, row, after);
  return row != NULL ? GDK_ACTION_MOVE : 0;
}

static void on_drop_leave(GtkDropTarget *target, gpointer data) {
  (void)target;
  mark_drop(data, NULL, FALSE);
}

static gboolean on_drop(GtkDropTarget *target, const GValue *value, double x, double y,
                        gpointer data) {
  (void)target;
  (void)value;
  Sidebar *sidebar = data;
  gboolean after = FALSE;
  GtkWidget *row = drop_row(sidebar, x, y, &after);
  if (row == NULL) return FALSE;
  // Copied: the move binds the rows again.
  char *dragged = g_strdup(sidebar->dragged);
  char *over = g_strdup(g_object_get_data(G_OBJECT(row), TOKEN_KEY));
  end_drag(sidebar);
  sidebar->callbacks.dropped(sidebar->callbacks.context, dragged, over, after);
  g_free(dragged);
  g_free(over);
  return TRUE;
}

static void add_dragging(Sidebar *sidebar) {
  GtkCssProvider *provider = gtk_css_provider_new();
  gtk_css_provider_load_from_string(
      provider,
      ".polyvibe-drop-before { box-shadow: 0 -2px 0 0 currentColor; }"
      ".polyvibe-drop-after { box-shadow: 0 2px 0 0 currentColor; }"
      "button.polyvibe-children { min-height: 0; min-width: 0; padding: 1px 7px 1px 6px;"
      " margin: 2px 0 0 -6px; border-radius: 99px; font-weight: normal;"
      " background: alpha(currentColor, 0.08); }"
      "button.polyvibe-children:hover { background: alpha(currentColor, 0.15); }");
  gtk_style_context_add_provider_for_display(gdk_display_get_default(),
                                             GTK_STYLE_PROVIDER(provider),
                                             GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  g_object_unref(provider);
  GtkDragSource *source = gtk_drag_source_new();
  gtk_drag_source_set_actions(source, GDK_ACTION_MOVE);
  g_signal_connect(source, "prepare", G_CALLBACK(on_drag_prepare), sidebar);
  g_signal_connect(source, "drag-begin", G_CALLBACK(on_drag_begin), sidebar);
  g_signal_connect(source, "drag-end", G_CALLBACK(on_drag_end), sidebar);
  gtk_widget_add_controller(sidebar->view, GTK_EVENT_CONTROLLER(source));
  GtkDropTarget *target = gtk_drop_target_new(row_type(), GDK_ACTION_MOVE);
  g_signal_connect(target, "motion", G_CALLBACK(on_drop_motion), sidebar);
  g_signal_connect(target, "leave", G_CALLBACK(on_drop_leave), sidebar);
  g_signal_connect(target, "drop", G_CALLBACK(on_drop), sidebar);
  gtk_widget_add_controller(sidebar->view, GTK_EVENT_CONTROLLER(target));
}

static void on_menu_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
  (void)parameter;
  Sidebar *sidebar = data;
  int identifier = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(action), "polyvibe-id"));
  sidebar->callbacks.menu_chosen(sidebar->callbacks.context, identifier);
}

/// The keyboard goes back where it was: GTK gives it to the first control it finds, "Archived".
/// Before what the entry chosen does, which can take it.
static void on_menu_closed(GtkPopover *popover, gpointer data) {
  Sidebar *sidebar = data;
  GtkWidget *before = sidebar->keyboard;
  g_clear_weak_pointer(&sidebar->keyboard);
  GtkRoot *root = gtk_widget_get_root(sidebar->box);
  GtkWidget *focus = root != NULL ? gtk_root_get_focus(root) : NULL;
  // A click elsewhere has taken it.
  if (focus != NULL && focus != GTK_WIDGET(popover) &&
      !gtk_widget_is_ancestor(focus, GTK_WIDGET(popover)))
    return;
  if (before == NULL || !gtk_widget_get_mapped(before) || !gtk_widget_grab_focus(before))
    gtk_widget_grab_focus(sidebar->view);
}

void *polyvibe_sidebar_new(const char *accessible_name, PolyvibeSidebarCallbacks callbacks) {
  Sidebar *sidebar = g_new0(Sidebar, 1);
  sidebar->callbacks = callbacks;
  sidebar->rows = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, row_free);
  sidebar->bound = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
  sidebar->selected = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
  sidebar->strings = gtk_string_list_new(NULL);
  // The selection model takes the list's reference; the sidebar keeps a borrowed one.
  sidebar->selection = GTK_SELECTION_MODEL(gtk_multi_selection_new(G_LIST_MODEL(sidebar->strings)));
  g_signal_connect(sidebar->selection, "selection-changed", G_CALLBACK(on_selection_changed),
                   sidebar);

  GtkListItemFactory *factory = gtk_signal_list_item_factory_new();
  g_signal_connect(factory, "setup", G_CALLBACK(on_setup), sidebar);
  g_signal_connect(factory, "bind", G_CALLBACK(on_bind), sidebar);
  g_signal_connect(factory, "unbind", G_CALLBACK(on_unbind), sidebar);

  // The view takes both references.
  sidebar->view = gtk_list_view_new(g_object_ref(sidebar->selection), factory);
  gtk_widget_add_css_class(sidebar->view, "navigation-sidebar");
  gtk_list_view_set_enable_rubberband(GTK_LIST_VIEW(sidebar->view), FALSE);
  gtk_accessible_update_property(GTK_ACCESSIBLE(sidebar->view), GTK_ACCESSIBLE_PROPERTY_LABEL,
                                 accessible_name, -1);
  g_signal_connect(sidebar->view, "activate", G_CALLBACK(on_activate), sidebar);

  GtkEventController *keys = gtk_event_controller_key_new();
  gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE);
  g_signal_connect(keys, "key-pressed", G_CALLBACK(on_key), sidebar);
  gtk_widget_add_controller(sidebar->view, keys);

  GtkGesture *click = gtk_gesture_click_new();
  gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click), 0);
  gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(click), GTK_PHASE_CAPTURE);
  g_signal_connect(click, "pressed", G_CALLBACK(on_pressed), sidebar);
  g_signal_connect(click, "released", G_CALLBACK(on_released), sidebar);
  gtk_widget_add_controller(sidebar->view, GTK_EVENT_CONTROLLER(click));
  add_dragging(sidebar);

  sidebar->scrolled = gtk_scrolled_window_new();
  gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(sidebar->scrolled), GTK_POLICY_NEVER,
                                 GTK_POLICY_AUTOMATIC);
  gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(sidebar->scrolled), sidebar->view);
  gtk_widget_set_vexpand(sidebar->scrolled, TRUE);
  gtk_widget_set_hexpand(sidebar->scrolled, TRUE);

  // A box around it, whose layout manager places the popover: a list view does not.
  sidebar->box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
  gtk_box_append(GTK_BOX(sidebar->box), sidebar->scrolled);
  g_object_ref_sink(sidebar->box);

  sidebar->popover = gtk_popover_menu_new_from_model(NULL);
  gtk_popover_set_has_arrow(GTK_POPOVER(sidebar->popover), FALSE);
  gtk_widget_set_halign(sidebar->popover, GTK_ALIGN_START);
  gtk_widget_set_parent(sidebar->popover, sidebar->box);
  g_signal_connect(sidebar->popover, "closed", G_CALLBACK(on_menu_closed), sidebar);
  return sidebar;
}

void *polyvibe_sidebar_widget(void *handle) {
  return ((Sidebar *)handle)->box;
}

void polyvibe_sidebar_set_row(void *handle, const char *token, int kind, const char *title,
                              const char *detail, const char *status, int tone, int attention,
                              const char *color_hex, const char *monogram, const char *symbol,
                              const char *icon, const char *trailing,
                              int indent, int expanded, const char *accessible) {
  Sidebar *sidebar = handle;
  Row *line = g_new0(Row, 1);
  line->kind = kind;
  line->title = g_strdup(title);
  line->detail = g_strdup(detail);
  line->status = g_strdup(status);
  line->tone = tone;
  line->attention = attention;
  line->color = g_strdup(color_hex);
  line->icon = g_strdup(icon);
  line->monogram = g_strdup(monogram);
  line->symbol = g_strdup(symbol);
  line->trailing = g_strdup(trailing);
  line->indent = indent;
  line->expanded = expanded;
  line->accessible = g_strdup(accessible);
  // Kept until `set_children` says them again: hidden in between, their button would be out of the
  // pointer's reach until the next frame, and a second click would select the row.
  Row *before = g_hash_table_lookup(sidebar->rows, token);
  if (before != NULL) {
    line->children = g_steal_pointer(&before->children);
    line->children_action = g_steal_pointer(&before->children_action);
    line->children_tooltip = g_steal_pointer(&before->children_tooltip);
    line->children_attention = before->children_attention;
    line->children_expanded = before->children_expanded;
    line->children_icon = g_steal_pointer(&before->children_icon);
    line->children_arrow = g_steal_pointer(&before->children_arrow);
  }
  g_hash_table_replace(sidebar->rows, g_strdup(token), line);
  GtkWidget *row = g_hash_table_lookup(sidebar->bound, token);
  if (row != NULL) apply(g_object_get_data(G_OBJECT(row), ITEM_KEY), row, line);
}

void polyvibe_sidebar_set_children(void *handle, const char *token, const char *words,
                                   const char *action, const char *tooltip, int attention,
                                   int expanded, const char *icon, const char *arrow) {
  Sidebar *sidebar = handle;
  Row *line = g_hash_table_lookup(sidebar->rows, token);
  if (line == NULL || (words == NULL && line->children == NULL)) return;
  g_free(line->children);
  g_free(line->children_action);
  g_free(line->children_tooltip);
  g_free(line->children_icon);
  g_free(line->children_arrow);
  line->children = g_strdup(words);
  line->children_action = g_strdup(action);
  line->children_tooltip = g_strdup(tooltip);
  line->children_attention = attention;
  line->children_expanded = expanded;
  line->children_icon = g_strdup(icon);
  line->children_arrow = g_strdup(arrow);
  GtkWidget *row = g_hash_table_lookup(sidebar->bound, token);
  if (row != NULL) apply_children(row, line);
}

int polyvibe_sidebar_children_point(void *handle, const char *token, double *x, double *y) {
  Sidebar *sidebar = handle;
  GtkWidget *row = g_hash_table_lookup(sidebar->bound, token);
  graphene_rect_t bounds;
  if (row == NULL || !gtk_widget_get_mapped(child(row, "children")) ||
      !gtk_widget_compute_bounds(child(row, "children"), sidebar->box, &bounds)) {
    return 0;
  }
  *x = bounds.origin.x + bounds.size.width / 2;
  *y = bounds.origin.y + bounds.size.height / 2;
  return 1;
}

void polyvibe_sidebar_set_tokens(void *handle, const char *const *tokens, size_t count) {
  Sidebar *sidebar = handle;
  guint length = g_list_model_get_n_items(G_LIST_MODEL(sidebar->strings));
  guint prefix = 0;
  while (prefix < length && prefix < count &&
         strcmp(gtk_string_list_get_string(sidebar->strings, prefix), tokens[prefix]) == 0) {
    prefix++;
  }
  guint suffix = 0;
  while (suffix < length - prefix && suffix < count - prefix &&
         strcmp(gtk_string_list_get_string(sidebar->strings, length - 1 - suffix),
                tokens[count - 1 - suffix]) == 0) {
    suffix++;
  }
  guint removed = length - prefix - suffix;
  guint added = (guint)count - prefix - suffix;
  if (removed == 0 && added == 0) return;
  // The row a splice takes out loses the focus with it: the one that had it gets it back where
  // it lands.
  char *focused = NULL;
  guint position = 0;
  const char *token = removed > 0 ? focused_token(sidebar, &position) : NULL;
  if (token != NULL && position >= prefix && position < prefix + removed) {
    focused = g_strdup(token);
  }
  const char **additions = g_new0(const char *, added + 1);
  for (guint index = 0; index < added; index++) additions[index] = tokens[prefix + index];
  sidebar->applying = TRUE;
  gtk_string_list_splice(sidebar->strings, prefix, removed, additions);
  sidebar->applying = FALSE;
  g_free(additions);
  if (focused != NULL) {
    for (guint index = 0; index < added; index++) {
      if (strcmp(tokens[prefix + index], focused) == 0) {
        gtk_list_view_scroll_to(GTK_LIST_VIEW(sidebar->view), prefix + index,
                                GTK_LIST_SCROLL_FOCUS, NULL);
        break;
      }
    }
    // On a child folded away: its coordinator takes it, or Right would no longer unfold.
    const char *above = prefix > 0 ? tokens[prefix - 1] : NULL;
    Row *line = above != NULL ? g_hash_table_lookup(sidebar->rows, above) : NULL;
    gboolean is_back = FALSE;
    for (size_t index = 0; !is_back && index < count; index++) {
      is_back = strcmp(tokens[index], focused) == 0;
    }
    if (!is_back && line != NULL && line->children_action != NULL && !line->children_expanded) {
      gtk_list_view_scroll_to(GTK_LIST_VIEW(sidebar->view), prefix - 1, GTK_LIST_SCROLL_FOCUS,
                              NULL);
    }
    g_free(focused);
  }
}

void polyvibe_sidebar_set_selection(void *handle, const char *const *tokens, size_t count) {
  Sidebar *sidebar = handle;
  GHashTable *wanted = g_hash_table_new(g_str_hash, g_str_equal);
  for (size_t index = 0; index < count; index++) g_hash_table_add(wanted, (gpointer)tokens[index]);
  gboolean changed = g_hash_table_size(wanted) != g_hash_table_size(sidebar->selected);
  for (size_t index = 0; !changed && index < count; index++) {
    changed = !g_hash_table_contains(sidebar->selected, tokens[index]);
  }
  if (changed) remember_selection(sidebar, tokens, count);
  guint length = g_list_model_get_n_items(G_LIST_MODEL(sidebar->strings));
  GtkBitset *selected = gtk_bitset_new_empty();
  guint first = G_MAXUINT;
  for (guint position = 0; position < length; position++) {
    if (g_hash_table_contains(wanted, gtk_string_list_get_string(sidebar->strings, position))) {
      gtk_bitset_add(selected, position);
      if (first == G_MAXUINT) first = position;
    }
  }
  GtkBitset *current = gtk_selection_model_get_selection(sidebar->selection);
  if (!gtk_bitset_equals(current, selected)) {
    GtkBitset *mask = gtk_bitset_new_empty();
    gtk_bitset_add_range(mask, 0, length);
    sidebar->applying = TRUE;
    gtk_selection_model_set_selection(sidebar->selection, selected, mask);
    sidebar->applying = FALSE;
    gtk_bitset_unref(mask);
    if (changed && first != G_MAXUINT) {
      gtk_list_view_scroll_to(GTK_LIST_VIEW(sidebar->view), first, GTK_LIST_SCROLL_NONE, NULL);
    }
  }
  gtk_bitset_unref(current);
  gtk_bitset_unref(selected);
  g_hash_table_unref(wanted);
}

/// Closes a level's current section into its menu.
static void close_section(GMenu *menu, GMenu *section) {
  if (g_menu_model_get_n_items(G_MENU_MODEL(section)) > 0) {
    g_menu_append_section(menu, NULL, G_MENU_MODEL(section));
  }
  g_object_unref(section);
}

typedef struct {
  GMenu *menu;
  GMenu *section;
  const char *title;
} Level;

int polyvibe_sidebar_row_bounds(void *handle, const char *token, double *x, double *y,
                                double *width, double *height) {
  Sidebar *sidebar = handle;
  GtkWidget *row = g_hash_table_lookup(sidebar->bound, token);
  graphene_rect_t bounds;
  if (row == NULL || !gtk_widget_compute_bounds(row, sidebar->box, &bounds)) return 0;
  *x = bounds.origin.x;
  *y = bounds.origin.y;
  *width = bounds.size.width;
  *height = bounds.size.height;
  return 1;
}

/// The model of a menu, its actions added to `actions`, which goes by the name `group`; `chosen` is
/// connected to each of them.
static GMenu *build_menu(const PolyvibeMenuEntry *entries, size_t count, GSimpleActionGroup *actions,
                         const char *group, GCallback chosen, gpointer data) {
  Level levels[8];
  int depth = 0;
  levels[0] = (Level){g_menu_new(), g_menu_new(), NULL};
  for (size_t index = 0; index < count; index++) {
    const PolyvibeMenuEntry *entry = &entries[index];
    Level *level = &levels[depth];
    switch (entry->kind) {
      case POLYVIBE_MENU_ACTION:
      case POLYVIBE_MENU_TOGGLE: {
        char *name = g_strdup_printf("c%d", entry->identifier);
        GSimpleAction *action =
            entry->kind == POLYVIBE_MENU_TOGGLE
                ? g_simple_action_new_stateful(name, NULL, g_variant_new_boolean(entry->on))
                : g_simple_action_new(name, NULL);
        g_simple_action_set_enabled(action, entry->enabled);
        g_object_set_data(G_OBJECT(action), "polyvibe-id", GINT_TO_POINTER(entry->identifier));
        g_signal_connect(action, "activate", chosen, data);
        g_action_map_add_action(G_ACTION_MAP(actions), G_ACTION(action));
        g_object_unref(action);
        char *detailed = g_strdup_printf("%s.%s", group, name);
        g_menu_append(level->section, entry->title, detailed);
        g_free(detailed);
        g_free(name);
        break;
      }
      case POLYVIBE_MENU_SEPARATOR:
        close_section(level->menu, level->section);
        level->section = g_menu_new();
        break;
      case POLYVIBE_MENU_SUBMENU_START:
        if (depth + 1 < 8) {
          depth++;
          levels[depth] = (Level){g_menu_new(), g_menu_new(), entry->title};
        }
        break;
      case POLYVIBE_MENU_SUBMENU_END:
        if (depth > 0) {
          Level *inner = &levels[depth];
          close_section(inner->menu, inner->section);
          GMenuItem *item = g_menu_item_new_submenu(inner->title, G_MENU_MODEL(inner->menu));
          depth--;
          g_menu_append_item(levels[depth].section, item);
          g_object_unref(item);
          g_object_unref(inner->menu);
        }
        break;
      default:
        break;
    }
  }
  while (depth > 0) {
    Level *inner = &levels[depth];
    close_section(inner->menu, inner->section);
    g_object_unref(inner->menu);
    depth--;
  }
  close_section(levels[0].menu, levels[0].section);
  return levels[0].menu;
}

/// A menu opened on a widget, until it closes or the widget goes.
typedef struct {
  GtkWidget *widget;
  GtkWidget *popover;
  gulong destroyed;
  guint ending;
  void (*chosen)(void *context, int identifier);
  void (*closed)(void *context);
  void *context;
} WidgetMenu;

static gboolean widget_menu_end(gpointer data) {
  WidgetMenu *menu = data;
  g_signal_handler_disconnect(menu->widget, menu->destroyed);
  g_signal_handlers_disconnect_by_data(menu->popover, menu);
  gtk_widget_unparent(menu->popover);
  menu->closed(menu->context);
  g_free(menu);
  return G_SOURCE_REMOVE;
}

static void on_widget_menu_closed(GtkPopover *popover, gpointer data) {
  WidgetMenu *menu = data;
  // Not at once: the entry pressed is told after its menu has closed.
  if (menu->ending == 0) menu->ending = g_idle_add(widget_menu_end, menu);
}

// Its button hidden takes the menu off the screen without closing it.
static void on_widget_menu_unmapped(GtkWidget *popover, gpointer data) {
  on_widget_menu_closed(GTK_POPOVER(popover), data);
}

static void on_widget_menu_destroyed(GtkWidget *widget, gpointer data) {
  WidgetMenu *menu = data;
  if (menu->ending != 0) g_source_remove(menu->ending);
  widget_menu_end(menu);
}

static void on_widget_menu_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
  WidgetMenu *menu = data;
  menu->chosen(menu->context,
               GPOINTER_TO_INT(g_object_get_data(G_OBJECT(action), "polyvibe-id")));
}

void *polyvibe_menu_show(void *widget, const PolyvibeMenuEntry *entries, size_t count,
                         void (*chosen)(void *context, int identifier),
                         void (*closed)(void *context), void *context) {
  WidgetMenu *menu = g_new0(WidgetMenu, 1);
  menu->widget = widget;
  menu->chosen = chosen;
  menu->closed = closed;
  menu->context = context;
  GSimpleActionGroup *actions = g_simple_action_group_new();
  GMenu *model =
      build_menu(entries, count, actions, "menu", G_CALLBACK(on_widget_menu_action), menu);
  menu->popover = gtk_popover_menu_new_from_model(G_MENU_MODEL(model));
  g_object_unref(model);
  gtk_widget_insert_action_group(menu->popover, "menu", G_ACTION_GROUP(actions));
  g_object_unref(actions);
  gtk_popover_set_has_arrow(GTK_POPOVER(menu->popover), FALSE);
  gtk_popover_set_position(GTK_POPOVER(menu->popover), GTK_POS_TOP);
  gtk_widget_set_halign(menu->popover, GTK_ALIGN_START);
  gtk_widget_set_parent(menu->popover, menu->widget);
  g_signal_connect(menu->popover, "closed", G_CALLBACK(on_widget_menu_closed), menu);
  g_signal_connect(menu->popover, "unmap", G_CALLBACK(on_widget_menu_unmapped), menu);
  menu->destroyed =
      g_signal_connect(menu->widget, "destroy", G_CALLBACK(on_widget_menu_destroyed), menu);
  gtk_popover_popup(GTK_POPOVER(menu->popover));
  return menu->popover;
}

void polyvibe_menu_close(void *menu) { gtk_popover_popdown(GTK_POPOVER(menu)); }

void polyvibe_sidebar_show_menu(void *handle, const PolyvibeMenuEntry *entries, size_t count,
                                double x, double y, const char *at_row) {
  Sidebar *sidebar = handle;
  GSimpleActionGroup *actions = g_simple_action_group_new();
  GMenu *model =
      build_menu(entries, count, actions, "sidebar", G_CALLBACK(on_menu_action), sidebar);
  gtk_widget_insert_action_group(sidebar->box, "sidebar", G_ACTION_GROUP(actions));
  g_object_unref(actions);
  gtk_popover_menu_set_menu_model(GTK_POPOVER_MENU(sidebar->popover), G_MENU_MODEL(model));
  g_object_unref(model);

  // Where the menu points: the click, or under the row for the keyboard.
  graphene_point_t point = GRAPHENE_POINT_INIT((float)x, (float)y);
  graphene_point_t placed = GRAPHENE_POINT_INIT(8, 8);
  if (at_row != NULL) {
    GtkWidget *row = g_hash_table_lookup(sidebar->bound, at_row);
    graphene_rect_t bounds;
    if (row != NULL && gtk_widget_compute_bounds(row, sidebar->box, &bounds)) {
      placed = GRAPHENE_POINT_INIT(bounds.origin.x + 16, bounds.origin.y + bounds.size.height);
    }
  } else if (!gtk_widget_compute_point(sidebar->view, sidebar->box, &point, &placed)) {
    placed = point;
  }
  GdkRectangle rectangle = {(int)placed.x, (int)placed.y, 1, 1};
  gtk_popover_set_pointing_to(GTK_POPOVER(sidebar->popover), &rectangle);
  if (!gtk_widget_get_visible(sidebar->popover)) {
    GtkRoot *root = gtk_widget_get_root(sidebar->box);
    g_set_weak_pointer(&sidebar->keyboard, root != NULL ? gtk_root_get_focus(root) : NULL);
  }
  gtk_popover_popup(GTK_POPOVER(sidebar->popover));
}
