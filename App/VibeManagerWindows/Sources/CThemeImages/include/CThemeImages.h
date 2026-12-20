#pragma once
#include <stddef.h>

int polyvibe_theme_jpeg(const unsigned char *data, size_t count, int maximum_side,
                        size_t maximum_pixels, char **output, size_t *length);
void polyvibe_free_theme_image(char *output);
int polyvibe_register_font(const char *path);
