// The avatars' images on Windows and Linux (#510), read and written by the system: WIC on Windows,
// gdk-pixbuf on Linux. The Mac has ImageIO, and never builds this.
//
// Pixels are 8-bit RGBA, not premultiplied, row after row from the top, without padding. An
// orientation written in the file is not applied, and a colour profile is not converted.
#ifndef VIBE_CDESKTOPIMAGES_H
#define VIBE_CDESKTOPIMAGES_H

#include <stddef.h>
#include <stdint.h>

enum {
  VIBE_IMAGE_OK = 0,
  VIBE_IMAGE_UNREADABLE = 1,
};

// The size a PNG or a JPEG declares, read from its header: no pixel is decoded, nothing of the
// image's size is allocated.
int vibe_image_size(const uint8_t *data, size_t count, int *width, int *height);

// Decodes a PNG or a JPEG into `rgba`, `width * height * 4` bytes. An image whose size is not the
// one given — `vibe_image_size`'s — is not read.
int vibe_image_decode(const uint8_t *data, size_t count, int width, int height, uint8_t *rgba);

// Encodes `rgba` as a PNG, to be freed with `vibe_image_free`.
int vibe_image_encode_png(
    const uint8_t *rgba, int width, int height, uint8_t **png, size_t *count);
void vibe_image_free(uint8_t *png);

#endif
