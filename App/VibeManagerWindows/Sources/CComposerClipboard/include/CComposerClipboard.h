#pragma once
#include <stdint.h>
#include <stdlib.h>

// Returns an owned BMP file, freed with free(), or NULL for a clipboard without a bitmap.
uint8_t *polyvibe_clipboard_bitmap(size_t *length);
