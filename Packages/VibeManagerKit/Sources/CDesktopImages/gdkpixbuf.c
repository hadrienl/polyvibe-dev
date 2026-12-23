#ifdef __linux__

#include "CDesktopImages.h"

#include <gdk-pixbuf/gdk-pixbuf.h>
#include <string.h>

typedef struct {
  // The size to decode; 0 to read the header alone.
  int wanted_width;
  int wanted_height;
  int width;
  int height;
  gboolean stopped;
} Reading;

static void size_prepared(GdkPixbufLoader *loader, int width, int height, gpointer context) {
  Reading *reading = context;
  reading->width = width;
  reading->height = height;
  if (width <= 0 || height <= 0 || width != reading->wanted_width ||
      height != reading->wanted_height) {
    // A size of zero stops the loader before it allocates the image, as gdk_pixbuf_get_file_info
    // does; nothing more is written to it.
    reading->stopped = TRUE;
    gdk_pixbuf_loader_set_size(loader, 0, 0);
  }
}

// The loader of the only two formats read, whatever else the system's gdk-pixbuf knows.
static GdkPixbufLoader *loader_for(const uint8_t *data, size_t count) {
  static const uint8_t png[] = {0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A};
  static const uint8_t jpeg[] = {0xFF, 0xD8, 0xFF};
  if (count >= sizeof png && memcmp(data, png, sizeof png) == 0) {
    return gdk_pixbuf_loader_new_with_type("png", NULL);
  }
  if (count >= sizeof jpeg && memcmp(data, jpeg, sizeof jpeg) == 0) {
    return gdk_pixbuf_loader_new_with_type("jpeg", NULL);
  }
  return NULL;
}

// Writes the file in chunks, until its end or until `size_prepared` stops it.
static gboolean feed(GdkPixbufLoader *loader, Reading *reading, const uint8_t *data, size_t count) {
  gboolean written = TRUE;
  for (size_t offset = 0; written && !reading->stopped && offset < count; offset += 65536) {
    written =
        gdk_pixbuf_loader_write(loader, data + offset, MIN((size_t)65536, count - offset), NULL);
  }
  gboolean closed = gdk_pixbuf_loader_close(loader, NULL);
  return written && closed && !reading->stopped;
}

int vibe_image_size(const uint8_t *data, size_t count, int *width, int *height) {
  GdkPixbufLoader *loader = data ? loader_for(data, count) : NULL;
  if (!loader) return VIBE_IMAGE_UNREADABLE;
  Reading reading = {0};
  g_signal_connect(loader, "size-prepared", G_CALLBACK(size_prepared), &reading);
  feed(loader, &reading, data, count);
  g_object_unref(loader);
  if (reading.width <= 0 || reading.height <= 0) return VIBE_IMAGE_UNREADABLE;
  *width = reading.width;
  *height = reading.height;
  return VIBE_IMAGE_OK;
}

int vibe_image_decode(const uint8_t *data, size_t count, int width, int height, uint8_t *rgba) {
  if (width <= 0 || height <= 0 || !rgba) return VIBE_IMAGE_UNREADABLE;
  GdkPixbufLoader *loader = data ? loader_for(data, count) : NULL;
  if (!loader) return VIBE_IMAGE_UNREADABLE;
  Reading reading = {.wanted_width = width, .wanted_height = height};
  g_signal_connect(loader, "size-prepared", G_CALLBACK(size_prepared), &reading);
  int status = VIBE_IMAGE_UNREADABLE;
  if (feed(loader, &reading, data, count)) {
    GdkPixbuf *image = gdk_pixbuf_loader_get_pixbuf(loader);
    if (image && gdk_pixbuf_get_width(image) == width && gdk_pixbuf_get_height(image) == height &&
        gdk_pixbuf_get_bits_per_sample(image) == 8 && gdk_pixbuf_get_n_channels(image) >= 3) {
      const guint8 *pixels = gdk_pixbuf_read_pixels(image);
      int channels = gdk_pixbuf_get_n_channels(image);
      gboolean has_alpha = gdk_pixbuf_get_has_alpha(image) && channels == 4;
      size_t stride = (size_t)gdk_pixbuf_get_rowstride(image);
      for (int y = 0; y < height; y++) {
        const guint8 *source = pixels + (size_t)y * stride;
        uint8_t *target = rgba + (size_t)y * (size_t)width * 4;
        for (int x = 0; x < width; x++, source += channels, target += 4) {
          target[0] = source[0];
          target[1] = source[1];
          target[2] = source[2];
          target[3] = has_alpha ? source[3] : 255;
        }
      }
      status = VIBE_IMAGE_OK;
    }
  }
  g_object_unref(loader);
  return status;
}

int vibe_image_encode_png(
    const uint8_t *rgba, int width, int height, uint8_t **png, size_t *count) {
  if (!rgba || width <= 0 || height <= 0 || width > G_MAXINT / 4) return VIBE_IMAGE_UNREADABLE;
  GdkPixbuf *image = gdk_pixbuf_new_from_data(
      rgba, GDK_COLORSPACE_RGB, TRUE, 8, width, height, width * 4, NULL, NULL);
  if (!image) return VIBE_IMAGE_UNREADABLE;
  gchar *written = NULL;
  gsize size = 0;
  gboolean saved = gdk_pixbuf_save_to_buffer(image, &written, &size, "png", NULL, NULL);
  g_object_unref(image);
  if (!saved) return VIBE_IMAGE_UNREADABLE;
  *png = (uint8_t *)written;
  *count = size;
  return VIBE_IMAGE_OK;
}

void vibe_image_free(uint8_t *png) { g_free(png); }

#endif
