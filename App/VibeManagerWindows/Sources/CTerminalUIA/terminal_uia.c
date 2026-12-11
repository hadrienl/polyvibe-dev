// The terminal's text for UI Automation on Windows (#744): WinUI's text pattern written by hand.
//
// XAML asks the terminal's automation peer for its text pattern and receives the `ITextProvider`
// made here; Narrator then asks it for the document, the selection — the caret, as a degenerate
// range — and the ranges' text by character, word, line and document, as it asks Windows
// Terminal's. The text is the Mac's (`TerminalAccessibleText`): the history then the screen, one
// line per row. UI Automation calls in from its own threads: a lock guards the text.
#include "CTerminalUIA.h"

#define COBJMACROS
#include <windows.h>
#include <inspectable.h>
#include <winstring.h>
#include <stdlib.h>
#include <string.h>
#include <wctype.h>

// Win32's macros that would rename the interfaces' members.
#undef FindText
#undef GetClassName

#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "runtimeobject.lib")

// WinUI's interfaces (Microsoft.UI.Xaml.Automation.Provider), declared here as their C headers
// declare them (swift-winui's CWinRT, `Microsoft.UI.Xaml.Automation.Provider.h`): the
// application's manifest does not depend on swift-winui itself. Enumerations pass as integers.
typedef int Unit;
typedef int Endpoint;
typedef int Selection;
typedef struct { FLOAT X; FLOAT Y; } ScreenPoint;
typedef struct ElementVtbl ElementVtbl;
typedef struct { const ElementVtbl *lpVtbl; } Element;
// IRawElementProviderSimple: only its IUnknown part is used here.
struct ElementVtbl {
  HRESULT(STDMETHODCALLTYPE *QueryInterface)(Element *This, REFIID riid, void **object);
  ULONG(STDMETHODCALLTYPE *AddRef)(Element *This);
  ULONG(STDMETHODCALLTYPE *Release)(Element *This);
};
typedef struct TextRange TextRange;
typedef struct TextRangeVtbl {
  HRESULT(STDMETHODCALLTYPE *QueryInterface)(TextRange *This, REFIID riid, void **object);
  ULONG(STDMETHODCALLTYPE *AddRef)(TextRange *This);
  ULONG(STDMETHODCALLTYPE *Release)(TextRange *This);
  HRESULT(STDMETHODCALLTYPE *GetIids)(TextRange *This, ULONG *count, IID **iids);
  HRESULT(STDMETHODCALLTYPE *GetRuntimeClassName)(TextRange *This, HSTRING *name);
  HRESULT(STDMETHODCALLTYPE *GetTrustLevel)(TextRange *This, TrustLevel *level);
  HRESULT(STDMETHODCALLTYPE *Clone)(TextRange *This, TextRange **result);
  HRESULT(STDMETHODCALLTYPE *Compare)(TextRange *This, TextRange *other, boolean *result);
  HRESULT(STDMETHODCALLTYPE *CompareEndpoints)(TextRange *This, Endpoint endpoint,
                                               TextRange *other, Endpoint target, INT32 *result);
  HRESULT(STDMETHODCALLTYPE *ExpandToEnclosingUnit)(TextRange *This, Unit unit);
  HRESULT(STDMETHODCALLTYPE *FindAttribute)(TextRange *This, INT32 attribute, IInspectable *value,
                                            boolean backward, TextRange **result);
  HRESULT(STDMETHODCALLTYPE *FindText)(TextRange *This, HSTRING text, boolean backward,
                                       boolean ignoreCase, TextRange **result);
  HRESULT(STDMETHODCALLTYPE *GetAttributeValue)(TextRange *This, INT32 attribute,
                                                IInspectable **result);
  HRESULT(STDMETHODCALLTYPE *GetBoundingRectangles)(TextRange *This, UINT32 *count,
                                                    DOUBLE **result);
  HRESULT(STDMETHODCALLTYPE *GetEnclosingElement)(TextRange *This, Element **result);
  HRESULT(STDMETHODCALLTYPE *GetText)(TextRange *This, INT32 maxLength, HSTRING *result);
  HRESULT(STDMETHODCALLTYPE *Move)(TextRange *This, Unit unit, INT32 count, INT32 *result);
  HRESULT(STDMETHODCALLTYPE *MoveEndpointByUnit)(TextRange *This, Endpoint endpoint, Unit unit,
                                                 INT32 count, INT32 *result);
  HRESULT(STDMETHODCALLTYPE *MoveEndpointByRange)(TextRange *This, Endpoint endpoint,
                                                  TextRange *other, Endpoint target);
  HRESULT(STDMETHODCALLTYPE *Select)(TextRange *This);
  HRESULT(STDMETHODCALLTYPE *AddToSelection)(TextRange *This);
  HRESULT(STDMETHODCALLTYPE *RemoveFromSelection)(TextRange *This);
  HRESULT(STDMETHODCALLTYPE *ScrollIntoView)(TextRange *This, boolean alignToTop);
  HRESULT(STDMETHODCALLTYPE *GetChildren)(TextRange *This, UINT32 *count, Element ***result);
} TextRangeVtbl;
struct TextRange { const TextRangeVtbl *lpVtbl; };
typedef struct TextProvider TextProvider;
typedef struct TextProviderVtbl {
  HRESULT(STDMETHODCALLTYPE *QueryInterface)(TextProvider *This, REFIID riid, void **object);
  ULONG(STDMETHODCALLTYPE *AddRef)(TextProvider *This);
  ULONG(STDMETHODCALLTYPE *Release)(TextProvider *This);
  HRESULT(STDMETHODCALLTYPE *GetIids)(TextProvider *This, ULONG *count, IID **iids);
  HRESULT(STDMETHODCALLTYPE *GetRuntimeClassName)(TextProvider *This, HSTRING *name);
  HRESULT(STDMETHODCALLTYPE *GetTrustLevel)(TextProvider *This, TrustLevel *level);
  HRESULT(STDMETHODCALLTYPE *get_DocumentRange)(TextProvider *This, TextRange **value);
  HRESULT(STDMETHODCALLTYPE *get_SupportedTextSelection)(TextProvider *This, Selection *value);
  HRESULT(STDMETHODCALLTYPE *GetSelection)(TextProvider *This, UINT32 *count,
                                           TextRange ***result);
  HRESULT(STDMETHODCALLTYPE *GetVisibleRanges)(TextProvider *This, UINT32 *count,
                                               TextRange ***result);
  HRESULT(STDMETHODCALLTYPE *RangeFromChild)(TextProvider *This, Element *child,
                                             TextRange **result);
  HRESULT(STDMETHODCALLTYPE *RangeFromPoint)(TextProvider *This, ScreenPoint point,
                                             TextRange **result);
} TextProviderVtbl;
struct TextProvider { const TextProviderVtbl *lpVtbl; };

// Microsoft.UI.Xaml.Automation.Text and SupportedTextSelection.
#define UNIT_CHARACTER 0
#define UNIT_FORMAT 1
#define UNIT_WORD 2
#define UNIT_LINE 3
#define UNIT_PARAGRAPH 4
#define UNIT_PAGE 5
#define UNIT_DOCUMENT 6
#define ENDPOINT_START 0
#define SELECTION_SINGLE 1

// WinUI's interfaces (Microsoft.UI.Xaml.Automation.Provider), whose identifiers the headers
// declare without defining; the run checks the first against XAML's own text pattern.
static const IID kTextProviderIID = {
    0x37e7dce6, 0xfe7a, 0x56a7, {0xa4, 0x7a, 0x94, 0x62, 0x87, 0x2c, 0x67, 0xef}};
static const IID kTextRangeIID = {
    0x84210361, 0x6ce2, 0x5084, {0xbf, 0x3b, 0x28, 0xaf, 0xa6, 0xe9, 0x85, 0x1f}};
static const IID kUnknownIID = {
    0x00000000, 0x0000, 0x0000, {0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};
static const IID kInspectableIID = {
    0xaf86e2e0, 0xb12d, 0x4c6a, {0x9c, 0x5a, 0xd7, 0xaa, 0x65, 0x10, 0x1e, 0x90}};
// Called from any thread, without marshalling: the lock makes it so.
static const IID kAgileIID = {
    0x94ea2b94, 0xe9cc, 0x49e0, {0xc0, 0xff, 0xee, 0x64, 0xca, 0x8f, 0x5b, 0x90}};

static int same_iid(REFIID a, const IID *b) { return memcmp(a, b, sizeof(IID)) == 0; }

// MARK: - The text

struct PolyvibeUIAText {
  volatile LONG references;
  SRWLOCK lock;
  WCHAR *units;
  UINT32 length;
  UINT32 caret;
  UINT32 visible_start;
  UINT32 visible_end;
  Element *element;
};

static void text_retain(PolyvibeUIAText *text) { InterlockedIncrement(&text->references); }

static void text_release(PolyvibeUIAText *text) {
  if (InterlockedDecrement(&text->references) != 0) return;
  if (text->element != NULL) text->element->lpVtbl->Release(text->element);
  free(text->units);
  free(text);
}

PolyvibeUIAText *polyvibe_uia_text_new(void) {
  PolyvibeUIAText *text = calloc(1, sizeof(PolyvibeUIAText));
  if (text == NULL) return NULL;
  text->references = 1;
  InitializeSRWLock(&text->lock);
  return text;
}

void polyvibe_uia_text_release(PolyvibeUIAText *text) {
  if (text != NULL) text_release(text);
}

void polyvibe_uia_text_set_element(PolyvibeUIAText *text, void *element) {
  Element *next = (Element *)element;
  if (next != NULL) next->lpVtbl->AddRef(next);
  AcquireSRWLockExclusive(&text->lock);
  Element *previous = text->element;
  text->element = next;
  ReleaseSRWLockExclusive(&text->lock);
  if (previous != NULL) previous->lpVtbl->Release(previous);
}

void polyvibe_uia_text_update(PolyvibeUIAText *text, const uint16_t *units, uint32_t length,
                              uint32_t caret, uint32_t visible_start, uint32_t visible_end) {
  WCHAR *copy = malloc(((size_t)length + 1) * sizeof(WCHAR));
  if (copy == NULL) return;
  if (length > 0) memcpy(copy, units, (size_t)length * sizeof(WCHAR));
  copy[length] = 0;
  AcquireSRWLockExclusive(&text->lock);
  WCHAR *previous = text->units;
  text->units = copy;
  text->length = length;
  text->caret = caret > length ? length : caret;
  text->visible_end = visible_end > length ? length : visible_end;
  text->visible_start = visible_start > text->visible_end ? text->visible_end : visible_start;
  ReleaseSRWLockExclusive(&text->lock);
  free(previous);
}

// MARK: - Units, under the lock

static int is_space(WCHAR c) { return c == L' ' || c == L'\t' || c == L'\n' || c == L'\r'; }

static int is_low_surrogate(WCHAR c) { return c >= 0xDC00 && c <= 0xDFFF; }

// A unit the text does not have counts as the next larger it has, as UI Automation asks: a
// format run is a word; a paragraph, a line (a terminal's row); a page, the document.
static Unit effective(Unit unit) {
  switch (unit) {
    case UNIT_FORMAT: return UNIT_WORD;
    case UNIT_PARAGRAPH: return UNIT_LINE;
    case UNIT_PAGE: return UNIT_DOCUMENT;
    default: return unit;
  }
}

// Whether a unit starts at `position`; the text's two ends are boundaries of every unit.
static int is_boundary(const PolyvibeUIAText *text, UINT32 position, Unit unit) {
  if (position == 0 || position >= text->length) return 1;
  const WCHAR *units = text->units;
  switch (effective(unit)) {
    case UNIT_CHARACTER: return !is_low_surrogate(units[position]);
    case UNIT_WORD:
      return units[position - 1] == L'\n' ||
             (!is_space(units[position]) && is_space(units[position - 1]));
    case UNIT_LINE: return units[position - 1] == L'\n';
    default: return 0;
  }
}

static UINT32 next_boundary(const PolyvibeUIAText *text, UINT32 position, Unit unit) {
  if (position >= text->length) return text->length;
  UINT32 next = position + 1;
  while (next < text->length && !is_boundary(text, next, unit)) next++;
  return next;
}

static UINT32 previous_boundary(const PolyvibeUIAText *text, UINT32 position, Unit unit) {
  if (position == 0) return 0;
  UINT32 previous = position - 1;
  while (previous > 0 && !is_boundary(text, previous, unit)) previous--;
  return previous;
}

// Whether a unit, empty, starts at the text's very end: the line after a last newline — the
// cursor's, as `TerminalAccessibleText` keeps it, after a program's output.
static int starts_at_end(const PolyvibeUIAText *text, Unit unit) {
  Unit kind = effective(unit);
  if (kind != UNIT_LINE && kind != UNIT_WORD) return 0;
  return text->length > 0 && text->units[text->length - 1] == L'\n';
}

// MARK: - Ranges

typedef struct {
  const TextRangeVtbl *lpVtbl;
  volatile LONG references;
  PolyvibeUIAText *text;
  UINT32 start;
  UINT32 end;
} Range;

static const TextRangeVtbl range_vtbl;

static TextRange *range_new(PolyvibeUIAText *text, UINT32 start, UINT32 end) {
  Range *range = calloc(1, sizeof(Range));
  if (range == NULL) return NULL;
  range->lpVtbl = &range_vtbl;
  range->references = 1;
  range->text = text;
  text_retain(text);
  range->start = start;
  range->end = end < start ? start : end;
  return (TextRange *)range;
}

// The range's ends within the text as it is now: it may have shrunk since the range was made.
// Ranges are written under the text's lock held exclusively: UI Automation calls from its threads.
static void clamp(Range *range) {
  UINT32 length = range->text->length;
  if (range->end > length) range->end = length;
  if (range->start > range->end) range->start = range->end;
}

// Whether `other` is one of these ranges, which alone can be compared or moved to.
static Range *as_range(TextRange *other) {
  if (other == NULL || other->lpVtbl != &range_vtbl) return NULL;
  return (Range *)other;
}

static HRESULT STDMETHODCALLTYPE range_query(TextRange *this, REFIID iid, void **object) {
  if (object == NULL) return E_POINTER;
  if (same_iid(iid, &kUnknownIID) || same_iid(iid, &kInspectableIID) ||
      same_iid(iid, &kTextRangeIID) || same_iid(iid, &kAgileIID)) {
    *object = this;
    this->lpVtbl->AddRef(this);
    return S_OK;
  }
  *object = NULL;
  return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE range_add_ref(TextRange *this) {
  return (ULONG)InterlockedIncrement(&((Range *)this)->references);
}

static ULONG STDMETHODCALLTYPE range_release(TextRange *this) {
  Range *range = (Range *)this;
  LONG left = InterlockedDecrement(&range->references);
  if (left == 0) {
    text_release(range->text);
    free(range);
  }
  return (ULONG)left;
}

static HRESULT STDMETHODCALLTYPE get_iids(const IID *iid, ULONG *count, IID **iids) {
  if (count == NULL || iids == NULL) return E_POINTER;
  *iids = CoTaskMemAlloc(sizeof(IID));
  if (*iids == NULL) return E_OUTOFMEMORY;
  **iids = *iid;
  *count = 1;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_get_iids(TextRange *this, ULONG *count, IID **iids) {
  return get_iids(&kTextRangeIID, count, iids);
}

static HRESULT class_name(const WCHAR *name, HSTRING *result) {
  if (result == NULL) return E_POINTER;
  return WindowsCreateString(name, (UINT32)wcslen(name), result);
}

static HRESULT STDMETHODCALLTYPE range_class_name(TextRange *this, HSTRING *name) {
  return class_name(L"Polyvibe.TerminalTextRange", name);
}

static HRESULT STDMETHODCALLTYPE range_trust(TextRange *this, TrustLevel *level) {
  if (level == NULL) return E_POINTER;
  *level = BaseTrust;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_clone(TextRange *this, TextRange **result) {
  if (result == NULL) return E_POINTER;
  Range *range = (Range *)this;
  AcquireSRWLockExclusive(&range->text->lock);
  *result = range_new(range->text, range->start, range->end);
  ReleaseSRWLockExclusive(&range->text->lock);
  return *result == NULL ? E_OUTOFMEMORY : S_OK;
}

static HRESULT STDMETHODCALLTYPE range_compare(TextRange *this, TextRange *other, boolean *result) {
  if (result == NULL) return E_POINTER;
  Range *range = (Range *)this;
  Range *target = as_range(other);
  if (target == NULL) return E_INVALIDARG;
  AcquireSRWLockExclusive(&range->text->lock);
  *result = target->text == range->text && target->start == range->start &&
            target->end == range->end;
  ReleaseSRWLockExclusive(&range->text->lock);
  return S_OK;
}

static UINT32 endpoint_of(const Range *range, Endpoint endpoint) {
  return endpoint == ENDPOINT_START ? range->start : range->end;
}

static void set_endpoint(Range *range, Endpoint endpoint, UINT32 position) {
  if (endpoint == ENDPOINT_START) {
    range->start = position;
    if (range->end < position) range->end = position;
  } else {
    range->end = position;
    if (range->start > position) range->start = position;
  }
}

static HRESULT STDMETHODCALLTYPE range_compare_endpoints(TextRange *this, Endpoint endpoint,
                                                         TextRange *other, Endpoint target_endpoint,
                                                         INT32 *result) {
  if (result == NULL) return E_POINTER;
  Range *range = (Range *)this;
  Range *target = as_range(other);
  if (target == NULL || target->text != range->text) return E_INVALIDARG;
  AcquireSRWLockExclusive(&range->text->lock);
  clamp(range);
  clamp(target);
  *result = (INT32)endpoint_of(range, endpoint) - (INT32)endpoint_of(target, target_endpoint);
  ReleaseSRWLockExclusive(&range->text->lock);
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_expand(TextRange *this, Unit unit) {
  Range *range = (Range *)this;
  PolyvibeUIAText *text = range->text;
  AcquireSRWLockExclusive(&text->lock);
  clamp(range);
  if (effective(unit) == UNIT_DOCUMENT) {
    range->start = 0;
    range->end = text->length;
  } else {
    UINT32 start = range->start;
    // At the very end, the last unit: a caret after the last line reads that line — unless the
    // text ends with a newline, after which the cursor's line is empty, as the Mac reads it.
    if (start == text->length && start > 0 && !starts_at_end(text, unit)) {
      start = previous_boundary(text, start, unit);
    }
    if (!is_boundary(text, start, unit)) start = previous_boundary(text, start, unit);
    range->start = start;
    range->end = next_boundary(text, start, unit);
  }
  ReleaseSRWLockExclusive(&text->lock);
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_find_attribute(TextRange *this, INT32 attribute,
                                                      IInspectable *value, boolean backward,
                                                      TextRange **result) {
  if (result == NULL) return E_POINTER;
  *result = NULL;
  return S_OK;
}

static WCHAR fold(WCHAR c, boolean ignore_case) { return ignore_case ? (WCHAR)towlower(c) : c; }

static HRESULT STDMETHODCALLTYPE range_find_text(TextRange *this, HSTRING needle, boolean backward,
                                                 boolean ignore_case, TextRange **result) {
  if (result == NULL) return E_POINTER;
  *result = NULL;
  Range *range = (Range *)this;
  PolyvibeUIAText *text = range->text;
  UINT32 count = 0;
  const WCHAR *wanted = WindowsGetStringRawBuffer(needle, &count);
  if (count == 0) return S_OK;
  AcquireSRWLockExclusive(&text->lock);
  clamp(range);
  if (range->end - range->start >= count) {
    UINT32 last = range->end - count;
    for (UINT32 step = 0; step <= last - range->start; step++) {
      UINT32 at = backward ? last - step : range->start + step;
      UINT32 matched = 0;
      while (matched < count &&
             fold(text->units[at + matched], ignore_case) == fold(wanted[matched], ignore_case)) {
        matched++;
      }
      if (matched == count) {
        *result = range_new(text, at, at + count);
        break;
      }
    }
  }
  ReleaseSRWLockExclusive(&text->lock);
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_attribute(TextRange *this, INT32 attribute,
                                                 IInspectable **result) {
  if (result == NULL) return E_POINTER;
  // No attribute is told: XAML answers that it is not supported.
  *result = NULL;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_rectangles(TextRange *this, UINT32 *count, DOUBLE **result) {
  if (count == NULL || result == NULL) return E_POINTER;
  *count = 0;
  *result = NULL;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_element(TextRange *this, Element **result) {
  if (result == NULL) return E_POINTER;
  PolyvibeUIAText *text = ((Range *)this)->text;
  AcquireSRWLockExclusive(&text->lock);
  *result = text->element;
  if (*result != NULL) (*result)->lpVtbl->AddRef(*result);
  ReleaseSRWLockExclusive(&text->lock);
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_text(TextRange *this, INT32 max_length, HSTRING *result) {
  if (result == NULL) return E_POINTER;
  if (max_length < -1) return E_INVALIDARG;
  Range *range = (Range *)this;
  AcquireSRWLockExclusive(&range->text->lock);
  clamp(range);
  UINT32 length = range->end - range->start;
  if (max_length >= 0 && (UINT32)max_length < length) {
    length = (UINT32)max_length;
    // Not half a surrogate pair.
    if (length > 0 && is_low_surrogate(range->text->units[range->start + length])) length--;
  }
  HRESULT hr = WindowsCreateString(range->text->units + range->start, length, result);
  ReleaseSRWLockExclusive(&range->text->lock);
  return hr;
}

// Moves `position` by `count` units: forward no further than the text's end, back no further
// than its start. Returns how many it moved.
static INT32 move_position(const PolyvibeUIAText *text, UINT32 *position, Unit unit, INT32 count) {
  INT32 moved = 0;
  if (effective(unit) == UNIT_DOCUMENT) {
    if (count > 0 && *position < text->length) {
      *position = text->length;
      moved = 1;
    } else if (count < 0 && *position > 0) {
      *position = 0;
      moved = -1;
    }
    return moved;
  }
  while (count > 0 && moved < count && *position < text->length) {
    *position = next_boundary(text, *position, unit);
    moved++;
  }
  while (count < 0 && moved > count && *position > 0) {
    *position = previous_boundary(text, *position, unit);
    moved--;
  }
  return moved;
}

static HRESULT STDMETHODCALLTYPE range_move(TextRange *this, Unit unit, INT32 count,
                                            INT32 *result) {
  if (result == NULL) return E_POINTER;
  Range *range = (Range *)this;
  PolyvibeUIAText *text = range->text;
  AcquireSRWLockExclusive(&text->lock);
  clamp(range);
  int degenerate = range->start == range->end;
  UINT32 position = range->start;
  if (!is_boundary(text, position, unit)) position = previous_boundary(text, position, unit);
  INT32 moved = 0;
  if (count > 0) {
    // A unit starts before the text's end: the end itself is one to move to only when an empty
    // line starts there (a last newline), or for a caret by character, after the last one.
    int end_allowed =
        starts_at_end(text, unit) || (degenerate && effective(unit) == UNIT_CHARACTER);
    while (moved < count) {
      UINT32 next = next_boundary(text, position, unit);
      if (next == position || (next >= text->length && !end_allowed)) break;
      position = next;
      moved++;
      if (position >= text->length) break;
    }
  } else if (count < 0) {
    moved = move_position(text, &position, unit, count);
  }
  range->start = position;
  range->end = degenerate ? position : next_boundary(text, position, unit);
  ReleaseSRWLockExclusive(&text->lock);
  *result = moved;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_move_endpoint_by_unit(TextRange *this, Endpoint endpoint,
                                                             Unit unit, INT32 count,
                                                             INT32 *result) {
  if (result == NULL) return E_POINTER;
  Range *range = (Range *)this;
  AcquireSRWLockExclusive(&range->text->lock);
  clamp(range);
  UINT32 position = endpoint_of(range, endpoint);
  *result = move_position(range->text, &position, unit, count);
  set_endpoint(range, endpoint, position);
  ReleaseSRWLockExclusive(&range->text->lock);
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_move_endpoint_by_range(TextRange *this, Endpoint endpoint,
                                                              TextRange *other,
                                                              Endpoint target_endpoint) {
  Range *range = (Range *)this;
  Range *target = as_range(other);
  if (target == NULL || target->text != range->text) return E_INVALIDARG;
  AcquireSRWLockExclusive(&range->text->lock);
  clamp(target);
  set_endpoint(range, endpoint, endpoint_of(target, target_endpoint));
  clamp(range);
  ReleaseSRWLockExclusive(&range->text->lock);
  return S_OK;
}

// Selecting from a screen reader is not offered: the terminal's selection is the mouse's.
static HRESULT STDMETHODCALLTYPE range_select(TextRange *this) { return S_OK; }

static HRESULT STDMETHODCALLTYPE range_scroll(TextRange *this, boolean align_to_top) {
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE range_children(TextRange *this, UINT32 *count,
                                                Element ***result) {
  if (count == NULL || result == NULL) return E_POINTER;
  *count = 0;
  *result = NULL;
  return S_OK;
}

static const TextRangeVtbl range_vtbl = {
    .QueryInterface = range_query,
    .AddRef = range_add_ref,
    .Release = range_release,
    .GetIids = range_get_iids,
    .GetRuntimeClassName = range_class_name,
    .GetTrustLevel = range_trust,
    .Clone = range_clone,
    .Compare = range_compare,
    .CompareEndpoints = range_compare_endpoints,
    .ExpandToEnclosingUnit = range_expand,
    .FindAttribute = range_find_attribute,
    .FindText = range_find_text,
    .GetAttributeValue = range_attribute,
    .GetBoundingRectangles = range_rectangles,
    .GetEnclosingElement = range_element,
    .GetText = range_text,
    .Move = range_move,
    .MoveEndpointByUnit = range_move_endpoint_by_unit,
    .MoveEndpointByRange = range_move_endpoint_by_range,
    .Select = range_select,
    .AddToSelection = range_select,
    .RemoveFromSelection = range_select,
    .ScrollIntoView = range_scroll,
    .GetChildren = range_children,
};

// MARK: - The provider

typedef struct {
  const TextProviderVtbl *lpVtbl;
  volatile LONG references;
  PolyvibeUIAText *text;
} Provider;

static HRESULT STDMETHODCALLTYPE provider_query(TextProvider *this, REFIID iid, void **object) {
  if (object == NULL) return E_POINTER;
  if (same_iid(iid, &kUnknownIID) || same_iid(iid, &kInspectableIID) ||
      same_iid(iid, &kTextProviderIID) || same_iid(iid, &kAgileIID)) {
    *object = this;
    this->lpVtbl->AddRef(this);
    return S_OK;
  }
  *object = NULL;
  return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE provider_add_ref(TextProvider *this) {
  return (ULONG)InterlockedIncrement(&((Provider *)this)->references);
}

static ULONG STDMETHODCALLTYPE provider_release(TextProvider *this) {
  Provider *provider = (Provider *)this;
  LONG left = InterlockedDecrement(&provider->references);
  if (left == 0) {
    text_release(provider->text);
    free(provider);
  }
  return (ULONG)left;
}

static HRESULT STDMETHODCALLTYPE provider_get_iids(TextProvider *this, ULONG *count, IID **iids) {
  return get_iids(&kTextProviderIID, count, iids);
}

static HRESULT STDMETHODCALLTYPE provider_class_name(TextProvider *this, HSTRING *name) {
  return class_name(L"Polyvibe.TerminalTextProvider", name);
}

static HRESULT STDMETHODCALLTYPE provider_trust(TextProvider *this, TrustLevel *level) {
  if (level == NULL) return E_POINTER;
  *level = BaseTrust;
  return S_OK;
}

static HRESULT one_range(PolyvibeUIAText *text, UINT32 start, UINT32 end, UINT32 *count,
                         TextRange ***result) {
  if (count == NULL || result == NULL) return E_POINTER;
  *count = 0;
  *result = CoTaskMemAlloc(sizeof(TextRange *));
  if (*result == NULL) return E_OUTOFMEMORY;
  (*result)[0] = range_new(text, start, end);
  if ((*result)[0] == NULL) {
    CoTaskMemFree(*result);
    *result = NULL;
    return E_OUTOFMEMORY;
  }
  *count = 1;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE provider_document(TextProvider *this, TextRange **result) {
  if (result == NULL) return E_POINTER;
  PolyvibeUIAText *text = ((Provider *)this)->text;
  AcquireSRWLockShared(&text->lock);
  *result = range_new(text, 0, text->length);
  ReleaseSRWLockShared(&text->lock);
  return *result == NULL ? E_OUTOFMEMORY : S_OK;
}

// One selection, the caret's, as on the Mac: a degenerate range Narrator reads the line of.
static HRESULT STDMETHODCALLTYPE provider_selection_kind(TextProvider *this, Selection *result) {
  if (result == NULL) return E_POINTER;
  *result = SELECTION_SINGLE;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE provider_selection(TextProvider *this, UINT32 *count,
                                                    TextRange ***result) {
  PolyvibeUIAText *text = ((Provider *)this)->text;
  AcquireSRWLockShared(&text->lock);
  UINT32 caret = text->caret;
  ReleaseSRWLockShared(&text->lock);
  return one_range(text, caret, caret, count, result);
}

static HRESULT STDMETHODCALLTYPE provider_visible(TextProvider *this, UINT32 *count,
                                                  TextRange ***result) {
  PolyvibeUIAText *text = ((Provider *)this)->text;
  AcquireSRWLockShared(&text->lock);
  UINT32 start = text->visible_start;
  UINT32 end = text->visible_end;
  ReleaseSRWLockShared(&text->lock);
  return one_range(text, start, end, count, result);
}

static HRESULT STDMETHODCALLTYPE provider_from_child(TextProvider *this, Element *child,
                                                     TextRange **result) {
  if (result == NULL) return E_POINTER;
  *result = NULL;
  // The text has no children.
  return E_INVALIDARG;
}

// The caret's place, for any point: no cell is mapped to the screen's coordinates yet.
static HRESULT STDMETHODCALLTYPE provider_from_point(TextProvider *this,
                                                     ScreenPoint point,
                                                     TextRange **result) {
  if (result == NULL) return E_POINTER;
  PolyvibeUIAText *text = ((Provider *)this)->text;
  AcquireSRWLockShared(&text->lock);
  *result = range_new(text, text->caret, text->caret);
  ReleaseSRWLockShared(&text->lock);
  return *result == NULL ? E_OUTOFMEMORY : S_OK;
}

static const TextProviderVtbl provider_vtbl = {
    .QueryInterface = provider_query,
    .AddRef = provider_add_ref,
    .Release = provider_release,
    .GetIids = provider_get_iids,
    .GetRuntimeClassName = provider_class_name,
    .GetTrustLevel = provider_trust,
    .get_DocumentRange = provider_document,
    .get_SupportedTextSelection = provider_selection_kind,
    .GetSelection = provider_selection,
    .GetVisibleRanges = provider_visible,
    .RangeFromChild = provider_from_child,
    .RangeFromPoint = provider_from_point,
};

void *polyvibe_uia_text_provider(PolyvibeUIAText *text) {
  Provider *provider = calloc(1, sizeof(Provider));
  if (provider == NULL) return NULL;
  provider->lpVtbl = &provider_vtbl;
  provider->references = 1;
  provider->text = text;
  text_retain(text);
  return provider;
}

// MARK: - Reading it as a client

static int32_t copy_string(HSTRING string, uint16_t **result, uint32_t *length) {
  UINT32 count = 0;
  const WCHAR *units = WindowsGetStringRawBuffer(string, &count);
  *result = malloc(((size_t)count + 1) * sizeof(uint16_t));
  if (*result == NULL) return E_OUTOFMEMORY;
  if (count > 0) memcpy(*result, units, (size_t)count * sizeof(uint16_t));
  *length = count;
  return S_OK;
}

int32_t polyvibe_uia_probe(void *object, uint16_t **document, uint32_t *document_length,
                           uint16_t **caret_line, uint32_t *caret_line_length) {
  *document = NULL;
  *caret_line = NULL;
  *document_length = 0;
  *caret_line_length = 0;
  IUnknown *unknown = (IUnknown *)object;
  TextProvider *provider = NULL;
  HRESULT hr = unknown->lpVtbl->QueryInterface(unknown, &kTextProviderIID, (void **)&provider);
  if (FAILED(hr)) return hr;

  TextRange *range = NULL;
  HSTRING string = NULL;
  hr = provider->lpVtbl->get_DocumentRange(provider, &range);
  if (SUCCEEDED(hr)) hr = range->lpVtbl->GetText(range, -1, &string);
  if (SUCCEEDED(hr)) hr = copy_string(string, document, document_length);
  WindowsDeleteString(string);
  string = NULL;
  if (range != NULL) range->lpVtbl->Release(range);
  range = NULL;

  UINT32 count = 0;
  TextRange **ranges = NULL;
  if (SUCCEEDED(hr)) hr = provider->lpVtbl->GetSelection(provider, &count, &ranges);
  if (SUCCEEDED(hr) && count < 1) hr = E_FAIL;
  if (SUCCEEDED(hr)) hr = ranges[0]->lpVtbl->ExpandToEnclosingUnit(ranges[0], UNIT_LINE);
  if (SUCCEEDED(hr)) hr = ranges[0]->lpVtbl->GetText(ranges[0], -1, &string);
  if (SUCCEEDED(hr)) hr = copy_string(string, caret_line, caret_line_length);
  WindowsDeleteString(string);
  for (UINT32 index = 0; index < count; index++) ranges[index]->lpVtbl->Release(ranges[index]);
  CoTaskMemFree(ranges);
  provider->lpVtbl->Release(provider);
  return hr;
}

int polyvibe_uia_is_text_provider(void *object) {
  if (object == NULL) return 0;
  IUnknown *unknown = (IUnknown *)object;
  void *provider = NULL;
  if (FAILED(unknown->lpVtbl->QueryInterface(unknown, &kTextProviderIID, &provider))) return 0;
  // The range's IID too, on XAML's own document range.
  TextRange *range = NULL;
  void *asked = NULL;
  int matches = 0;
  if (SUCCEEDED(((TextProvider *)provider)->lpVtbl->get_DocumentRange(provider, &range)) &&
      range != NULL) {
    if (SUCCEEDED(((IUnknown *)range)->lpVtbl->QueryInterface((IUnknown *)range, &kTextRangeIID,
                                                              &asked))) {
      ((IUnknown *)asked)->lpVtbl->Release((IUnknown *)asked);
      matches = 1;
    }
    range->lpVtbl->Release(range);
  }
  ((IUnknown *)provider)->lpVtbl->Release((IUnknown *)provider);
  return matches;
}
