#pragma once
#include <stddef.h>

int polyvibe_encode_image(const unsigned char *data, size_t count, int maximum_side,
                        size_t maximum_pixels, int png, char **output, size_t *length);
void polyvibe_free_theme_image(char *output);
int polyvibe_register_font(const char *path);
int polyvibe_has_font(const char *family);
