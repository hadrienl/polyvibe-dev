// The conversation's text view on Linux (#495): its tags, and the desktop's monospaced font.
#include "CConversationText.h"

#include <gtk/gtk.h>

static void *add_tag(void *table, const char *name, GtkTextTag *tag) {
  if (!gtk_text_tag_table_add(GTK_TEXT_TAG_TABLE(table), tag)) {
    // A tag of that name is there already: the table keeps it, this one goes.
    g_object_unref(tag);
    return gtk_text_tag_table_lookup(GTK_TEXT_TAG_TABLE(table), name);
  }
  // The table holds its own reference.
  g_object_unref(tag);
  return tag;
}

void *polyvibe_text_tag_new(void *table, const char *name, int bold, int italic,
                            int strikethrough, int underline, double scale, const char *family,
                            const char *foreground) {
  GtkTextTag *tag = gtk_text_tag_new(name);
  if (bold) g_object_set(tag, "weight", PANGO_WEIGHT_BOLD, NULL);
  if (italic) g_object_set(tag, "style", PANGO_STYLE_ITALIC, NULL);
  if (strikethrough) g_object_set(tag, "strikethrough", TRUE, NULL);
  if (underline) g_object_set(tag, "underline", PANGO_UNDERLINE_SINGLE, NULL);
  if (scale != 1.0) g_object_set(tag, "scale", scale, NULL);
  if (family) g_object_set(tag, "family", family, NULL);
  if (foreground) g_object_set(tag, "foreground", foreground, NULL);
  return add_tag(table, name, tag);
}

void *polyvibe_paragraph_tag_new(void *table, const char *name, int above, int below) {
  GtkTextTag *tag = gtk_text_tag_new(name);
  if (above > 0) g_object_set(tag, "pixels-above-lines", above, NULL);
  if (below > 0) g_object_set(tag, "pixels-below-lines", below, NULL);
  return add_tag(table, name, tag);
}

void polyvibe_paragraph_tag_margins(void *tag, int left, int right, int hanging) {
  g_object_set(tag, "left-margin", left, "right-margin", right, "indent", -hanging, NULL);
}

void polyvibe_paragraph_tag_tabs(void *tag, const int *stops, int count) {
  PangoTabArray *tabs = pango_tab_array_new(count, TRUE);
  for (int index = 0; index < count; index++) {
    pango_tab_array_set_tab(tabs, index, PANGO_TAB_LEFT, stops[index]);
  }
  g_object_set(tag, "tabs", tabs, NULL);
  pango_tab_array_free(tabs);
}

void polyvibe_paragraph_tag_center(void *tag) {
  g_object_set(tag, "justification", GTK_JUSTIFY_CENTER, NULL);
}

void polyvibe_paragraph_tag_trail(void *tag) {
  g_object_set(tag, "justification", GTK_JUSTIFY_RIGHT, NULL);
}

void polyvibe_paragraph_tag_flatten(void *tag) { g_object_set(tag, "size-points", 1.0, NULL); }

void polyvibe_paragraph_tag_veil(void *tag) {
  // Not 0: GTK takes a colour without any alpha for one that says nothing of it, and draws the text
  // opaque (`get_color`, gskpango.c). This one is under what a screen can show.
  const GdkRGBA unseen = {0, 0, 0, 1.f / 255};
  g_object_set(tag, "size-points", 1.0, "foreground-rgba", &unseen, NULL);
}

void polyvibe_text_tag_background(void *tag, const char *color) {
  g_object_set(tag, "background", color, NULL);
}

void *polyvibe_hidden_tag_new(void *table, const char *name) {
  GtkTextTag *tag = gtk_text_tag_new(name);
  g_object_set(tag, "invisible", TRUE, NULL);
  return add_tag(table, name, tag);
}

int polyvibe_text_width(void *view, const char *text, const char *family, int bold, double scale) {
  PangoLayout *layout = gtk_widget_create_pango_layout(GTK_WIDGET(view), text);
  PangoAttrList *attributes = pango_attr_list_new();
  if (family) pango_attr_list_insert(attributes, pango_attr_family_new(family));
  if (bold) pango_attr_list_insert(attributes, pango_attr_weight_new(PANGO_WEIGHT_BOLD));
  if (scale != 1.0) pango_attr_list_insert(attributes, pango_attr_scale_new(scale));
  pango_layout_set_attributes(layout, attributes);
  int width = 0;
  pango_layout_get_pixel_size(layout, &width, NULL);
  pango_attr_list_unref(attributes);
  g_object_unref(layout);
  return width;
}

static const char *BANDS_KEY = "polyvibe-text-bands";
static const char *ICONS_KEY = "polyvibe-text-icons";
static const char *POINTED_KEY = "polyvibe-text-pointed-icon";
static void (*snapshot_text_layer)(GtkTextView *, GtkTextViewLayer, GtkSnapshot *) = NULL;

static GdkRGBA rgba(unsigned int color) {
  return (GdkRGBA){((color >> 24) & 0xff) / 255.f, ((color >> 16) & 0xff) / 255.f,
                   ((color >> 8) & 0xff) / 255.f, (color & 0xff) / 255.f};
}

static void draw_band(GtkTextView *view, GtkSnapshot *snapshot, const PolyvibeTextBand *band,
                      const GdkRectangle *visible, int width) {
  GtkTextBuffer *buffer = gtk_text_view_get_buffer(view);
  GtkTextIter first, last;
  gtk_text_buffer_get_iter_at_offset(buffer, &first, band->start);
  gtk_text_buffer_get_iter_at_offset(buffer, &last, MAX(band->end - 1, band->start));
  int top, bottom, height;
  gtk_text_view_get_line_yrange(view, &first, &top, &height);
  if (top > visible->y + visible->height) return;
  gtk_text_view_get_line_yrange(view, &last, &bottom, &height);
  bottom += height;
  if (bottom < visible->y) return;
  double y = top + band->top;
  if (band->through) {
    GdkRectangle letters;
    gtk_text_view_get_iter_location(view, &first, &letters);
    y = letters.y + letters.height / 2;
  }
  graphene_rect_t bounds = GRAPHENE_RECT_INIT(
      (float)band->left, (float)y, (float)MAX(width - band->left - band->right, 0),
      (float)(band->height > 0 ? band->height : MAX(bottom - band->bottom - y, 0)));
  GskRoundedRect shape;
  gsk_rounded_rect_init_from_rect(&shape, &bounds, (float)band->radius);
  if (band->fill & 0xff) {
    GdkRGBA fill = rgba(band->fill);
    gtk_snapshot_push_rounded_clip(snapshot, &shape);
    gtk_snapshot_append_color(snapshot, &fill, &bounds);
    gtk_snapshot_pop(snapshot);
  }
  if (band->border & 0xff) {
    GdkRGBA color = rgba(band->border);
    const float widths[4] = {1, 1, 1, 1};
    const GdkRGBA colors[4] = {color, color, color, color};
    gtk_snapshot_append_border(snapshot, &shape, widths, colors);
  }
}

static void draw_icon(GtkTextView *view, GtkSnapshot *snapshot, const PolyvibeTextIcon *icon,
                      const GdkRectangle *visible, int width) {
  const int size = 16;
  GtkTextIter at;
  GdkRectangle line;
  gtk_text_buffer_get_iter_at_offset(gtk_text_view_get_buffer(view), &at, icon->at);
  gtk_text_view_get_iter_location(view, &at, &line);
  if (line.y > visible->y + visible->height || line.y + line.height < visible->y) return;
  GtkWidget *widget = GTK_WIDGET(view);
  GtkIconPaintable *paintable = gtk_icon_theme_lookup_icon(
      gtk_icon_theme_get_for_display(gtk_widget_get_display(widget)), icon->name, NULL, size,
      gtk_widget_get_scale_factor(widget), gtk_widget_get_direction(widget), 0);
  if (!paintable) return;
  double x = icon->x >= 0 ? icon->x : width + icon->x - size;
  const GdkRGBA color = rgba(icon->color);
  const GdkRGBA colors[4] = {color, color, color, color};
  gtk_snapshot_save(snapshot);
  gtk_snapshot_translate(
      snapshot, &GRAPHENE_POINT_INIT((float)x, (float)(line.y + (line.height - size) / 2)));
  gtk_symbolic_paintable_snapshot_symbolic(GTK_SYMBOLIC_PAINTABLE(paintable),
                                           GDK_SNAPSHOT(snapshot), size, size, colors, 4);
  gtk_snapshot_restore(snapshot);
  g_object_unref(paintable);
}

static const char *CELLS_KEY = "polyvibe-text-cells";

typedef struct {
  PolyvibeTextCell cell;
  /// Made when it is first drawn.
  PangoLayout *layout;
} KeptCell;

typedef struct {
  GArray *cells;
  GdkRGBA color, selection;
} KeptCells;

static void clear_cell(gpointer data) {
  KeptCell *kept = data;
  g_clear_object(&kept->layout);
  g_free((char *)kept->cell.markup);
}

static void free_cells(gpointer data) {
  KeptCells *kept = data;
  g_array_unref(kept->cells);
  g_free(kept);
}

static PangoLayout *cell_layout(GtkWidget *widget, const char *markup, int width) {
  PangoLayout *layout = gtk_widget_create_pango_layout(widget, NULL);
  pango_layout_set_markup(layout, markup, -1);
  pango_layout_set_width(layout, width * PANGO_SCALE);
  pango_layout_set_wrap(layout, PANGO_WRAP_WORD_CHAR);
  return layout;
}

int polyvibe_text_cell_height(void *view, const char *markup, int width) {
  PangoLayout *layout = cell_layout(GTK_WIDGET(view), markup, width);
  int height = 0;
  pango_layout_get_pixel_size(layout, NULL, &height);
  g_object_unref(layout);
  return height;
}

void polyvibe_text_cells(void *widget, const PolyvibeTextCell *cells, unsigned long count,
                         unsigned int color, unsigned int selection) {
  KeptCells *kept = NULL;
  if (count) {
    kept = g_new0(KeptCells, 1);
    kept->color = rgba(color);
    kept->selection = rgba(selection);
    kept->cells = g_array_sized_new(FALSE, TRUE, sizeof(KeptCell), (guint)count);
    g_array_set_clear_func(kept->cells, clear_cell);
    for (unsigned long index = 0; index < count; index++) {
      KeptCell cell = {cells[index], NULL};
      cell.cell.markup = g_strdup(cells[index].markup);
      g_array_append_val(kept->cells, cell);
    }
  }
  g_object_set_data_full(G_OBJECT(widget), CELLS_KEY, kept, free_cells);
  gtk_widget_queue_draw(GTK_WIDGET(widget));
}

static void cell_row(GtkTextView *view, const PolyvibeTextCell *cell, int *top, int *height) {
  GtkTextIter row;
  gtk_text_buffer_get_iter_at_offset(gtk_text_view_get_buffer(view), &row, cell->start);
  gtk_text_view_get_line_yrange(view, &row, top, height);
}

static void draw_cells(GtkTextView *view, GtkSnapshot *snapshot, KeptCells *kept) {
  GdkRectangle visible;
  gtk_text_view_get_visible_rect(view, &visible);
  GtkTextIter from, to;
  int selected_from = -1, selected_to = -1;
  if (gtk_text_buffer_get_selection_bounds(gtk_text_view_get_buffer(view), &from, &to)) {
    selected_from = gtk_text_iter_get_offset(&from);
    selected_to = gtk_text_iter_get_offset(&to);
  }
  for (guint index = 0; index < kept->cells->len; index++) {
    KeptCell *cell = &g_array_index(kept->cells, KeptCell, index);
    int top, height;
    cell_row(view, &cell->cell, &top, &height);
    if (top > visible.y + visible.height || top + height < visible.y) continue;
    if (!cell->layout) {
      cell->layout = cell_layout(GTK_WIDGET(view), cell->cell.markup, cell->cell.width);
    }
    double x = cell->cell.x, y = top + cell->cell.y;
    if (selected_from < cell->cell.end && selected_to > cell->cell.start) {
      int wide, tall;
      pango_layout_get_pixel_size(cell->layout, &wide, &tall);
      gtk_snapshot_append_color(snapshot, &kept->selection,
                                &GRAPHENE_RECT_INIT((float)x, (float)y, (float)wide, (float)tall));
    }
    gtk_snapshot_save(snapshot);
    gtk_snapshot_translate(snapshot, &GRAPHENE_POINT_INIT((float)x, (float)y));
    gtk_snapshot_append_layout(snapshot, cell->layout, &kept->color);
    gtk_snapshot_restore(snapshot);
  }
}

int polyvibe_text_cell_at(void *widget, double x, double y, int *byte) {
  GtkTextView *view = GTK_TEXT_VIEW(widget);
  KeptCells *kept = g_object_get_data(G_OBJECT(view), CELLS_KEY);
  if (!kept) return -1;
  int column, line;
  gtk_text_view_window_to_buffer_coords(view, GTK_TEXT_WINDOW_WIDGET, (int)x, (int)y, &column,
                                        &line);
  for (guint index = 0; index < kept->cells->len; index++) {
    KeptCell *cell = &g_array_index(kept->cells, KeptCell, index);
    if (!cell->layout || column < cell->cell.x || column > cell->cell.x + cell->cell.width) continue;
    int top, height;
    cell_row(view, &cell->cell, &top, &height);
    if (line < top || line > top + height) continue;
    int trailing;
    if (pango_layout_xy_to_index(cell->layout, (int)((column - cell->cell.x) * PANGO_SCALE),
                                 (int)((line - top - cell->cell.y) * PANGO_SCALE), byte,
                                 &trailing)) {
      return (int)index;
    }
  }
  return -1;
}

static const char *PICTURES_KEY = "polyvibe-text-pictures";

typedef struct {
  GArray *pictures;
  GdkRGBA ground;
} KeptPictures;

static void clear_picture(gpointer data) {
  g_clear_object((GdkTexture **)&((PolyvibeTextPicture *)data)->texture);
}

static void free_pictures(gpointer data) {
  KeptPictures *kept = data;
  g_array_unref(kept->pictures);
  g_free(kept);
}

void *polyvibe_texture_new(const void *png, unsigned long length) {
  GBytes *bytes = g_bytes_new(png, length);
  GdkTexture *texture = gdk_texture_new_from_bytes(bytes, NULL);
  g_bytes_unref(bytes);
  return texture;
}

void polyvibe_texture_free(void *texture) { g_object_unref(texture); }

void polyvibe_text_pictures(void *widget, const PolyvibeTextPicture *pictures, unsigned long count,
                            unsigned int ground) {
  KeptPictures *kept = NULL;
  if (count) {
    kept = g_new0(KeptPictures, 1);
    kept->ground = rgba(ground);
    kept->pictures = g_array_sized_new(FALSE, FALSE, sizeof(PolyvibeTextPicture), (guint)count);
    g_array_set_clear_func(kept->pictures, clear_picture);
    for (unsigned long index = 0; index < count; index++) {
      PolyvibeTextPicture picture = pictures[index];
      if (picture.texture) g_object_ref(picture.texture);
      g_array_append_val(kept->pictures, picture);
    }
  }
  g_object_set_data_full(G_OBJECT(widget), PICTURES_KEY, kept, free_pictures);
  gtk_widget_queue_draw(GTK_WIDGET(widget));
}

static void draw_pictures(GtkTextView *view, GtkSnapshot *snapshot, KeptPictures *kept) {
  GdkRectangle visible;
  gtk_text_view_get_visible_rect(view, &visible);
  for (guint index = 0; index < kept->pictures->len; index++) {
    PolyvibeTextPicture *picture = &g_array_index(kept->pictures, PolyvibeTextPicture, index);
    GtkTextIter line;
    int top, height;
    gtk_text_buffer_get_iter_at_offset(gtk_text_view_get_buffer(view), &line, picture->at);
    gtk_text_view_get_line_yrange(view, &line, &top, &height);
    if (top > visible.y + visible.height || top + height < visible.y) continue;
    graphene_rect_t bounds =
        GRAPHENE_RECT_INIT((float)picture->x, (float)(top + picture->y), (float)picture->width,
                           (float)picture->height);
    GskRoundedRect shape;
    gsk_rounded_rect_init_from_rect(&shape, &bounds, 8);
    gtk_snapshot_push_rounded_clip(snapshot, &shape);
    if (picture->texture) {
      gtk_snapshot_append_texture(snapshot, GDK_TEXTURE(picture->texture), &bounds);
    } else {
      gtk_snapshot_append_color(snapshot, &kept->ground, &bounds);
    }
    gtk_snapshot_pop(snapshot);
  }
}

static void snapshot_layer(GtkTextView *view, GtkTextViewLayer layer, GtkSnapshot *snapshot) {
  GArray *bands = g_object_get_data(G_OBJECT(view), BANDS_KEY);
  if (layer == GTK_TEXT_VIEW_LAYER_BELOW_TEXT && bands) {
    GdkRectangle visible;
    gtk_text_view_get_visible_rect(view, &visible);
    int width = gtk_widget_get_width(GTK_WIDGET(view));
    for (guint index = 0; index < bands->len; index++) {
      draw_band(view, snapshot, &g_array_index(bands, PolyvibeTextBand, index), &visible, width);
    }
  }
  GArray *icons = g_object_get_data(G_OBJECT(view), ICONS_KEY);
  if (layer == GTK_TEXT_VIEW_LAYER_BELOW_TEXT && icons) {
    GdkRectangle visible;
    gtk_text_view_get_visible_rect(view, &visible);
    int width = gtk_widget_get_width(GTK_WIDGET(view));
    for (guint index = 0; index < icons->len; index++) {
      draw_icon(view, snapshot, &g_array_index(icons, PolyvibeTextIcon, index), &visible, width);
    }
  }
  KeptPictures *pictures = g_object_get_data(G_OBJECT(view), PICTURES_KEY);
  if (layer == GTK_TEXT_VIEW_LAYER_BELOW_TEXT && pictures) draw_pictures(view, snapshot, pictures);
  KeptCells *cells = g_object_get_data(G_OBJECT(view), CELLS_KEY);
  if (layer == GTK_TEXT_VIEW_LAYER_BELOW_TEXT && cells) draw_cells(view, snapshot, cells);
  PolyvibeTextIcon *pointed = g_object_get_data(G_OBJECT(view), POINTED_KEY);
  if (layer == GTK_TEXT_VIEW_LAYER_BELOW_TEXT && pointed) {
    GdkRectangle visible;
    gtk_text_view_get_visible_rect(view, &visible);
    draw_icon(view, snapshot, pointed, &visible, gtk_widget_get_width(GTK_WIDGET(view)));
  }
  if (snapshot_text_layer) snapshot_text_layer(view, layer, snapshot);
}

void polyvibe_text_bands(void *widget, const PolyvibeTextBand *bands, unsigned long count) {
  GtkTextView *view = GTK_TEXT_VIEW(widget);
  if (!g_object_get_data(G_OBJECT(view), BANDS_KEY)) {
    // SwiftCrossUI makes the view: its class draws the bands of those that have some, and what it
    // drew before for all.
    GtkTextViewClass *text_class = GTK_TEXT_VIEW_GET_CLASS(view);
    if (text_class->snapshot_layer != snapshot_layer) {
      snapshot_text_layer = text_class->snapshot_layer;
      text_class->snapshot_layer = snapshot_layer;
    }
  }
  GArray *kept = g_array_sized_new(FALSE, FALSE, sizeof(PolyvibeTextBand), (guint)count);
  if (count) g_array_append_vals(kept, bands, (guint)count);
  g_object_set_data_full(G_OBJECT(view), BANDS_KEY, kept, (GDestroyNotify)g_array_unref);
  gtk_widget_queue_draw(GTK_WIDGET(view));
}

void polyvibe_text_icons(void *widget, const PolyvibeTextIcon *icons, unsigned long count) {
  GArray *kept = g_array_sized_new(FALSE, FALSE, sizeof(PolyvibeTextIcon), (guint)count);
  if (count) g_array_append_vals(kept, icons, (guint)count);
  // The names outlive the call.
  for (guint index = 0; index < kept->len; index++) {
    PolyvibeTextIcon *icon = &g_array_index(kept, PolyvibeTextIcon, index);
    icon->name = g_intern_string(icon->name);
  }
  g_object_set_data_full(G_OBJECT(widget), ICONS_KEY, kept, (GDestroyNotify)g_array_unref);
  gtk_widget_queue_draw(GTK_WIDGET(widget));
}

void polyvibe_text_pointed_icon(void *widget, const PolyvibeTextIcon *icon) {
  PolyvibeTextIcon *kept = NULL;
  if (icon) {
    kept = g_new(PolyvibeTextIcon, 1);
    *kept = *icon;
    kept->name = g_intern_string(icon->name);
  }
  g_object_set_data_full(G_OBJECT(widget), POINTED_KEY, kept, g_free);
  gtk_widget_queue_draw(GTK_WIDGET(widget));
}

typedef struct {
  void (*opening)(void *context, int offset);
  void (*chosen)(void *context, int index);
  void *context;
} TextMenu;

static void menu_chosen(GSimpleAction *action, GVariant *parameter, gpointer data) {
  (void)action;
  TextMenu *menu = data;
  menu->chosen(menu->context, g_variant_get_int32(parameter));
}

static void menu_pressed(GtkGestureClick *click, int count, double x, double y, gpointer data) {
  (void)count;
  TextMenu *menu = data;
  GtkTextView *view =
      GTK_TEXT_VIEW(gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(click)));
  int column, line;
  GtkTextIter at;
  gtk_text_view_window_to_buffer_coords(view, GTK_TEXT_WINDOW_WIDGET, (int)x, (int)y, &column,
                                        &line);
  gtk_text_view_get_iter_at_location(view, &at, column, line);
  menu->opening(menu->context, gtk_text_iter_get_offset(&at));
}

static gboolean menu_key(GtkEventControllerKey *keys, guint key, guint code, GdkModifierType state,
                         gpointer data) {
  (void)code;
  if (key != GDK_KEY_Menu && !(key == GDK_KEY_F10 && (state & GDK_SHIFT_MASK))) return FALSE;
  TextMenu *menu = data;
  GtkTextView *view = GTK_TEXT_VIEW(gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(keys)));
  GtkTextBuffer *buffer = gtk_text_view_get_buffer(view);
  GtkTextIter at;
  gtk_text_buffer_get_iter_at_mark(buffer, &at, gtk_text_buffer_get_insert(buffer));
  menu->opening(menu->context, gtk_text_iter_get_offset(&at));
  // The view opens it.
  return FALSE;
}

void polyvibe_text_menu_connect(void *widget, void (*opening)(void *context, int offset),
                                void (*chosen)(void *context, int index), void *context) {
  TextMenu *menu = g_new(TextMenu, 1);
  *menu = (TextMenu){opening, chosen, context};
  g_object_set_data_full(G_OBJECT(widget), "polyvibe-text-menu", menu, g_free);
  GSimpleActionGroup *actions = g_simple_action_group_new();
  GSimpleAction *action = g_simple_action_new("choose", G_VARIANT_TYPE_INT32);
  g_signal_connect(action, "activate", G_CALLBACK(menu_chosen), menu);
  g_action_map_add_action(G_ACTION_MAP(actions), G_ACTION(action));
  g_object_unref(action);
  gtk_widget_insert_action_group(GTK_WIDGET(widget), "conversation", G_ACTION_GROUP(actions));
  g_object_unref(actions);
  // Both before the view's own, which open it.
  GtkGesture *click = gtk_gesture_click_new();
  gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click), GDK_BUTTON_SECONDARY);
  gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(click), GTK_PHASE_CAPTURE);
  g_signal_connect(click, "pressed", G_CALLBACK(menu_pressed), menu);
  gtk_widget_add_controller(GTK_WIDGET(widget), GTK_EVENT_CONTROLLER(click));
  GtkEventController *keys = gtk_event_controller_key_new();
  gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE);
  g_signal_connect(keys, "key-pressed", G_CALLBACK(menu_key), menu);
  gtk_widget_add_controller(GTK_WIDGET(widget), keys);
}

void polyvibe_text_menu_entries(void *widget, const char *const *titles, int count) {
  GMenu *menu = g_menu_new();
  for (int index = 0; index < count; index++) {
    char *detailed = g_strdup_printf("conversation.choose(%d)", index);
    g_menu_append(menu, titles[index], detailed);
    g_free(detailed);
  }
  gtk_text_view_set_extra_menu(GTK_TEXT_VIEW(widget), count ? G_MENU_MODEL(menu) : NULL);
  g_object_unref(menu);
}

char *polyvibe_monospace_family(void) {
  // Read only where the schema is installed: g_settings_new aborts on a missing one.
  GSettingsSchemaSource *source = g_settings_schema_source_get_default();
  if (!source) return NULL;
  GSettingsSchema *schema =
      g_settings_schema_source_lookup(source, "org.gnome.desktop.interface", TRUE);
  if (!schema) return NULL;
  gboolean has_key = g_settings_schema_has_key(schema, "monospace-font-name");
  g_settings_schema_unref(schema);
  if (!has_key) return NULL;
  GSettings *settings = g_settings_new("org.gnome.desktop.interface");
  char *name = g_settings_get_string(settings, "monospace-font-name");
  g_object_unref(settings);
  if (!name) return NULL;
  PangoFontDescription *description = pango_font_description_from_string(name);
  g_free(name);
  const char *family = pango_font_description_get_family(description);
  char *result = family && *family ? g_strdup(family) : NULL;
  pango_font_description_free(description);
  return result;
}

void polyvibe_text_backdrop(void *view, const char *color, const char *image, const char *veil) {
    GtkWidget *widget = GTK_WIDGET(view);
    GtkCssProvider *provider = g_object_get_data(G_OBJECT(widget), "theme-css");
    if (!provider) {
        provider = gtk_css_provider_new();
        gtk_widget_add_css_class(widget, "conversation-themed");
        gtk_style_context_add_provider_for_display(gtk_widget_get_display(widget),
            GTK_STYLE_PROVIDER(provider), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
        g_object_set_data_full(G_OBJECT(widget), "theme-css", provider, g_object_unref);
    }
    char *layer = image ? g_strdup_printf("linear-gradient(%s,%s),url(\"%s\")", veil, veil, image)
                        : g_strdup("none");
    char *css = g_strdup_printf("textview.conversation-themed text { background-color:%s; "
                                "background-image:%s; background-size:cover; }", color, layer);
    gtk_css_provider_load_from_string(provider, css);
    g_free(css);
    g_free(layer);
}
