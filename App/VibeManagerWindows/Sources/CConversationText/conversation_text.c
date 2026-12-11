// The conversation's text view on Linux (#495): its tags, and the desktop's monospaced font.
#include "CConversationText.h"

#include <gtk/gtk.h>

void *polyvibe_text_tag_new(void *table, const char *name, int bold, int italic,
                            int strikethrough, int underline, double scale, const char *family,
                            const char *foreground, const char *paragraph_background,
                            int left_margin, int pixels_above) {
  GtkTextTag *tag = gtk_text_tag_new(name);
  if (bold) g_object_set(tag, "weight", PANGO_WEIGHT_BOLD, NULL);
  if (italic) g_object_set(tag, "style", PANGO_STYLE_ITALIC, NULL);
  if (strikethrough) g_object_set(tag, "strikethrough", TRUE, NULL);
  if (underline) g_object_set(tag, "underline", PANGO_UNDERLINE_SINGLE, NULL);
  if (scale != 1.0) g_object_set(tag, "scale", scale, NULL);
  if (family) g_object_set(tag, "family", family, NULL);
  if (foreground) g_object_set(tag, "foreground", foreground, NULL);
  if (paragraph_background) g_object_set(tag, "paragraph-background", paragraph_background, NULL);
  if (left_margin > 0) g_object_set(tag, "left-margin", left_margin, NULL);
  if (pixels_above > 0) g_object_set(tag, "pixels-above-lines", pixels_above, NULL);
  if (!gtk_text_tag_table_add(GTK_TEXT_TAG_TABLE(table), tag)) {
    // A tag of that name is there already: the table keeps it, this one goes.
    g_object_unref(tag);
    return gtk_text_tag_table_lookup(GTK_TEXT_TAG_TABLE(table), name);
  }
  // The table holds its own reference.
  g_object_unref(tag);
  return tag;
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
