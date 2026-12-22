// The terminal's drawing area on Linux, readable by screen readers (#744). Its widget is passed as
// an opaque pointer: GTK's types are SwiftCrossUI's module's to Swift, not this one's.
#ifndef C_TERMINAL_ACCESSIBLE_H
#define C_TERMINAL_ACCESSIBLE_H

#include <stddef.h>

/// A `GtkDrawingArea` with the role of a terminal, whose text is the one given it: a new
/// `GtkWidget *`, floating, as `gtk_drawing_area_new` returns it.
void *polyvibe_terminal_area_new(void);

/// Replaces `removed` characters at `start` (Unicode code points, as GTK counts) with `inserted`,
/// `length` bytes of UTF-8, and tells assistive technologies of the removal and the insertion.
void polyvibe_terminal_area_replace(void *area, unsigned int start, unsigned int removed,
                                    const char *inserted, size_t length);

/// Moves the caret, in characters, and tells assistive technologies if it moved.
void polyvibe_terminal_area_set_caret(void *area, unsigned int caret);

/// The text's length, in characters.
unsigned int polyvibe_terminal_area_length(void *area);

// A widget's accessible name (#493: the main menu's button, an icon only).
// `gtk_accessible_update_property` takes its values as C varargs, which Swift cannot pass.
void polyvibe_widget_set_accessible_label(void *widget, const char *label);

#endif
