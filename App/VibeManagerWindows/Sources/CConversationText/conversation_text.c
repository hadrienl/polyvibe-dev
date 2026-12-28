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
