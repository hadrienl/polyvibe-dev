// The terminal's text for UI Automation on Windows (#744): WinUI's `ITextProvider` and
// `ITextRangeProvider`, which swift-winui does not project to Swift, written as COM objects in C
// over a copy of the text Swift gives them. Pointers to COM interfaces pass as opaque pointers.
#ifndef C_TERMINAL_UIA_H
#define C_TERMINAL_UIA_H

#include <stdint.h>

typedef struct PolyvibeUIAText PolyvibeUIAText;

/// The text of one terminal, empty, its enclosing element (an `IRawElementProviderSimple *` of
/// WinUI's, kept with a reference) set later.
PolyvibeUIAText *polyvibe_uia_text_new(void);

/// The element the ranges are in, as `GetEnclosingElement` gives it; NULL until the peer has one.
void polyvibe_uia_text_set_element(PolyvibeUIAText *text, void *element);

/// Replaces the text: `length` UTF-16 units, the caret and the lines shown as offsets in them.
void polyvibe_uia_text_update(PolyvibeUIAText *text, const uint16_t *units, uint32_t length,
                              uint32_t caret, uint32_t visible_start, uint32_t visible_end);

/// A new reference to the text's `ITextProvider`, as an `IInspectable *`.
void *polyvibe_uia_text_provider(PolyvibeUIAText *text);

/// Drops Swift's reference; the ranges a client still holds keep the text until they go.
void polyvibe_uia_text_release(PolyvibeUIAText *text);

/// Reads `provider` through its COM interfaces, as a client of UI Automation reads it: the whole
/// document, and the line of the selection's start (the caret). Each string is allocated with
/// `malloc`, `*_length` UTF-16 units long; the caller frees them. Returns a failing `HRESULT`, or 0.
int32_t polyvibe_uia_probe(void *provider, uint16_t **document, uint32_t *document_length,
                           uint16_t **caret_line, uint32_t *caret_line_length);

/// Whether `object` answers `QueryInterface` for WinUI's `ITextProvider`, with the IID used here:
/// a check, against XAML's own text pattern, that the IID is WinUI's.
int polyvibe_uia_is_text_provider(void *object);

#endif
