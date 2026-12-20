#include "CThemeImages.h"
#include <gdk-pixbuf/gdk-pixbuf.h>

typedef struct {
    int side;
    size_t pixels;
    gboolean oversized;
} DecodeLimits;

static void prepare_size(GdkPixbufLoader *loader, int width, int height, gpointer context) {
    DecodeLimits *limits = context;
    if (width <= 0 || height <= 0 || (size_t)width > limits->pixels / height) {
        limits->oversized = TRUE;
        gdk_pixbuf_loader_set_size(loader, 1, 1);
        return;
    }
    int longest = MAX(width, height);
    if (longest > limits->side) {
        gdk_pixbuf_loader_set_size(loader, MAX(1, (gint64)width * limits->side / longest),
                                   MAX(1, (gint64)height * limits->side / longest));
    }
}

int polyvibe_encode_image(const unsigned char *data, size_t count, int maximum_side,
                        size_t maximum_pixels, int png, char **output, size_t *length) {
    DecodeLimits limits = { maximum_side, maximum_pixels, FALSE };
    GdkPixbufLoader *loader = gdk_pixbuf_loader_new();
    g_signal_connect(loader, "size-prepared", G_CALLBACK(prepare_size), &limits);
    gboolean decoded = gdk_pixbuf_loader_write(loader, data, count, NULL);
    gboolean complete = gdk_pixbuf_loader_close(loader, NULL);
    int status = limits.oversized ? 2 : 1;
    if (decoded && complete && !limits.oversized) {
        GdkPixbuf *source = gdk_pixbuf_loader_get_pixbuf(loader);
        GdkPixbuf *oriented = source ? gdk_pixbuf_apply_embedded_orientation(source) : NULL;
        if (oriented) {
            status = png ? (gdk_pixbuf_save_to_buffer(oriented, output, length, "png", NULL, NULL) ? 0 : 3)
                         : gdk_pixbuf_save_to_buffer(oriented, output, length, "jpeg", NULL,
                                               "quality", "85", NULL) ? 0 : 3;
            g_object_unref(oriented);
        }
    }
    g_object_unref(loader);
    return status;
}

void polyvibe_free_theme_image(char *output) { g_free(output); }

#include <fontconfig/fontconfig.h>

int polyvibe_register_font(const char *path) {
    return path && FcConfigAppFontAddFile(NULL, (const FcChar8 *)path);
}

int polyvibe_has_font(const char *family) {
    if (!family || !*family) return 0;
    FcPattern *pattern = FcPatternBuild(NULL, FC_FAMILY, FcTypeString, family, NULL);
    FcObjectSet *fields = FcObjectSetBuild(FC_FAMILY, NULL);
    FcFontSet *fonts = pattern && fields ? FcFontList(NULL, pattern, fields) : NULL;
    int found = fonts && fonts->nfont > 0;
    if (fonts) FcFontSetDestroy(fonts);
    if (fields) FcObjectSetDestroy(fields);
    if (pattern) FcPatternDestroy(pattern);
    return found;
}
