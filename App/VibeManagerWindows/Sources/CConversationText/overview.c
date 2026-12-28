// The overview of the conversation on Linux (#903). A widget of its own rather than a drawing area:
// GTK keeps the picture as a texture, and scrolling, which only moves the frame, draws nothing of the
// conversation again.
#include "CConversationText.h"
#include <gtk/gtk.h>

typedef struct {
  double y;
  char *name;
  int count;
  GdkRGBA color;
} Icon;

typedef struct {
  GtkWidget parent;
  GdkTexture *picture;
  GArray *icons;
  double frame_top, frame_height;
  GdkRGBA frame, border, text, outline;
  double opacity;
} PolyvibeOverview;

typedef struct {
  GtkWidgetClass parent;
} PolyvibeOverviewClass;

G_DEFINE_TYPE(PolyvibeOverview, polyvibe_overview, GTK_TYPE_WIDGET)

static GdkRGBA rgba(unsigned int color) {
  return (GdkRGBA){((color >> 24) & 0xff) / 255.f, ((color >> 16) & 0xff) / 255.f,
                   ((color >> 8) & 0xff) / 255.f, (color & 0xff) / 255.f};
}

static void clear_icon(gpointer data) { g_free(((Icon *)data)->name); }

static void draw_icon(GtkWidget *widget, GtkSnapshot *snapshot, const Icon *icon,
                      const GdkRGBA *text) {
  // The margin of the moments is 18 points wide.
  const int size = 12;
  GtkIconPaintable *paintable = gtk_icon_theme_lookup_icon(
      gtk_icon_theme_get_for_display(gtk_widget_get_display(widget)), icon->name, NULL, size,
      gtk_widget_get_scale_factor(widget), gtk_widget_get_direction(widget), 0);
  if (!paintable) return;
  const GdkRGBA colors[4] = {icon->color, icon->color, icon->color, icon->color};
  gtk_snapshot_save(snapshot);
  gtk_snapshot_translate(snapshot, &GRAPHENE_POINT_INIT(3, (float)(icon->y - size / 2.0)));
  gtk_symbolic_paintable_snapshot_symbolic(GTK_SYMBOLIC_PAINTABLE(paintable),
                                           GDK_SNAPSHOT(snapshot), size, size, colors, 4);
  gtk_snapshot_restore(snapshot);
  g_object_unref(paintable);
  if (icon->count < 2) return;
  char *words = g_strdup_printf("%d", icon->count);
  PangoLayout *layout = gtk_widget_create_pango_layout(widget, words);
  g_free(words);
  PangoFontDescription *font = pango_font_description_from_string("Sans Bold");
  pango_font_description_set_absolute_size(font, 8 * PANGO_SCALE);
  pango_layout_set_font_description(layout, font);
  pango_font_description_free(font);
  gtk_snapshot_save(snapshot);
  gtk_snapshot_translate(snapshot, &GRAPHENE_POINT_INIT(16, (float)(icon->y - 9)));
  gtk_snapshot_append_layout(snapshot, layout, text);
  gtk_snapshot_restore(snapshot);
  g_object_unref(layout);
}

static void overview_snapshot(GtkWidget *widget, GtkSnapshot *snapshot) {
  PolyvibeOverview *self = (PolyvibeOverview *)widget;
  float width = (float)gtk_widget_get_width(widget);
  float height = (float)gtk_widget_get_height(widget);
  graphene_rect_t bounds = GRAPHENE_RECT_INIT(0, 0, width, height);
  gtk_snapshot_push_clip(snapshot, &bounds);
  gtk_snapshot_append_color(snapshot, &self->border, &GRAPHENE_RECT_INIT(0, 0, 1, height));
  if (self->opacity < 1) gtk_snapshot_push_opacity(snapshot, self->opacity);
  if (self->picture) gtk_snapshot_append_texture(snapshot, self->picture, &bounds);
  for (guint index = 0; index < self->icons->len; index++) {
    draw_icon(widget, snapshot, &g_array_index(self->icons, Icon, index), &self->text);
  }
  if (self->opacity < 1) gtk_snapshot_pop(snapshot);
  if (self->frame_height > 0) {
    // Inside the outline, which would hide the few points it is at an end of a long conversation.
    float inset = self->outline.alpha > 0 ? 2 : 0;
    float tall = (float)self->frame_height;
    float top = CLAMP((float)self->frame_top, inset, MAX(height - inset - tall, inset));
    gtk_snapshot_append_color(snapshot, &self->frame, &GRAPHENE_RECT_INIT(0, top, width, tall));
  }
  if (self->outline.alpha > 0) {
    GskRoundedRect shape;
    gsk_rounded_rect_init_from_rect(&shape, &bounds, 4);
    const float widths[4] = {2, 2, 2, 2};
    const GdkRGBA colors[4] = {self->outline, self->outline, self->outline, self->outline};
    gtk_snapshot_append_border(snapshot, &shape, widths, colors);
  }
  gtk_snapshot_pop(snapshot);
}

static void overview_finalize(GObject *object) {
  PolyvibeOverview *self = (PolyvibeOverview *)object;
  g_clear_object(&self->picture);
  g_array_unref(self->icons);
  G_OBJECT_CLASS(polyvibe_overview_parent_class)->finalize(object);
}

static void polyvibe_overview_class_init(PolyvibeOverviewClass *class) {
  G_OBJECT_CLASS(class)->finalize = overview_finalize;
  GTK_WIDGET_CLASS(class)->snapshot = overview_snapshot;
  gtk_widget_class_set_css_name(GTK_WIDGET_CLASS(class), "polyvibe-overview");
  // The scale over it is what a screen reader reads.
  gtk_widget_class_set_accessible_role(GTK_WIDGET_CLASS(class), GTK_ACCESSIBLE_ROLE_PRESENTATION);
}

static void polyvibe_overview_init(PolyvibeOverview *self) {
  self->icons = g_array_new(FALSE, FALSE, sizeof(Icon));
  g_array_set_clear_func(self->icons, clear_icon);
  self->opacity = 1;
}

void *polyvibe_overview_new(void) { return g_object_new(polyvibe_overview_get_type(), NULL); }

void polyvibe_overview_picture(void *overview, const unsigned int *pixels, int width, int height) {
  PolyvibeOverview *self = overview;
  g_clear_object(&self->picture);
  if (width > 0 && height > 0) {
    gsize stride = (gsize)width * 4;
    GBytes *bytes = g_bytes_new(pixels, stride * (gsize)height);
    self->picture =
        gdk_memory_texture_new(width, height, GDK_MEMORY_B8G8R8A8_PREMULTIPLIED, bytes, stride);
    g_bytes_unref(bytes);
  }
  gtk_widget_queue_draw(GTK_WIDGET(self));
}

void polyvibe_overview_icons(void *overview, const PolyvibeOverviewIcon *icons,
                             unsigned long count) {
  PolyvibeOverview *self = overview;
  g_array_set_size(self->icons, 0);
  for (unsigned long index = 0; index < count; index++) {
    Icon icon = {icons[index].y, g_strdup(icons[index].name), icons[index].count,
                 rgba(icons[index].color)};
    g_array_append_val(self->icons, icon);
  }
  gtk_widget_queue_draw(GTK_WIDGET(self));
}

void polyvibe_overview_frame(void *overview, double top, double height, unsigned int color) {
  PolyvibeOverview *self = overview;
  self->frame_top = top;
  self->frame_height = height;
  self->frame = rgba(color);
  gtk_widget_queue_draw(GTK_WIDGET(self));
}

void polyvibe_overview_look(void *overview, unsigned int border, unsigned int text, double opacity,
                            unsigned int outline) {
  PolyvibeOverview *self = overview;
  self->border = rgba(border);
  self->text = rgba(text);
  self->opacity = opacity;
  self->outline = rgba(outline);
  gtk_widget_queue_draw(GTK_WIDGET(self));
}

void polyvibe_overview_style(const char *css) {
  static GtkCssProvider *provider = NULL;
  GdkDisplay *display = gdk_display_get_default();
  if (!display) return;
  if (!provider) {
    provider = gtk_css_provider_new();
    gtk_style_context_add_provider_for_display(display, GTK_STYLE_PROVIDER(provider),
                                               GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  }
  gtk_css_provider_load_from_string(provider, css);
}

void *polyvibe_overview_scale_new(void) {
  GtkWidget *scale = gtk_scale_new_with_range(GTK_ORIENTATION_VERTICAL, 0, 100, 1);
  gtk_scale_set_draw_value(GTK_SCALE(scale), FALSE);
  return scale;
}
