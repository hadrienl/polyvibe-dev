// The conversation's text view on Linux (#495): the styles of its text, made in C because GTK
// sets a tag's properties through variadic functions Swift cannot call. Widgets and tags are
// passed as opaque pointers: GTK's types are SwiftCrossUI's module's to Swift, not this one's.
#ifndef C_CONVERSATION_TEXT_H
#define C_CONVERSATION_TEXT_H

/// A new `GtkTextTag *` named `name`, added to `table` (a `GtkTextTagTable *`), which owns it.
/// `family`, `foreground` and `paragraph_background` may be NULL: left as the view's. Colours are
/// CSS colours (`#rrggbb`); `scale` multiplies the view's font size; `left_margin` and
/// `pixels_above` are in pixels.
void *polyvibe_text_tag_new(void *table, const char *name, int bold, int italic,
                            int strikethrough, int underline, double scale, const char *family,
                            const char *foreground, const char *paragraph_background,
                            int left_margin, int pixels_above);

/// The family of the monospaced font the desktop chose (`org.gnome.desktop.interface
/// monospace-font-name`, Adwaita Mono on GNOME 47+), or NULL when no desktop says: to free with
/// `g_free`.
char *polyvibe_monospace_family(void);

typedef int (*ComposerKey)(unsigned int key);
typedef int (*ComposerInsertion)(void *session, const char *text, const char *selection);
typedef void (*ComposerFile)(const char *path);
typedef void *(*ComposerPasteStart)(void);
typedef void (*ComposerPasteEnd)(void *session, const unsigned char *png, unsigned long length);
void polyvibe_composer_connect(void *widget, ComposerKey key, ComposerFile file,
                               ComposerPasteStart start, ComposerPasteEnd end, ComposerInsertion insertion);

/// The composer's field: its outline, the words shown while it is empty, whether it is written in.
void polyvibe_composer_state(void *widget, const char *placeholder, int editable);
/// Whether those words are on screen now.
int polyvibe_composer_shows_placeholder(void *widget);

void polyvibe_text_backdrop(void *view, const char *color, const char *image, const char *veil);

#endif
