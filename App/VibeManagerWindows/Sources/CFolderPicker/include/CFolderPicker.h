#pragma once
#include <stdint.h>

/// Asks for a folder with the system's file dialog, over `owner` (an HWND), which it holds until
/// it is closed. `title`, `button` and `initial` — the folder it opens on, or NULL — are UTF-16.
/// Returns the folder's path, freed with `polyvibe_folder_free`, or NULL when nothing was chosen.
uint16_t *polyvibe_choose_folder(void *owner, const uint16_t *title, const uint16_t *button,
                                 const uint16_t *initial);
/// Asks where to write a file named `name`, whose extension is `extension` — "zip" — described by
/// `kind`; the system asks before it replaces one. Freed and `NULL` as above.
uint16_t *polyvibe_choose_destination(void *owner, const uint16_t *title, const uint16_t *button,
                                      const uint16_t *name, const uint16_t *kind,
                                      const uint16_t *extension);
void polyvibe_folder_free(uint16_t *path);
