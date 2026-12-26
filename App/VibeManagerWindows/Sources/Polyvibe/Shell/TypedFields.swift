#if os(Linux) || os(Windows)
  import SwiftCrossUI

  #if os(Windows)
    import WinUI
    import WinUIBackend
  #else
    import CGtk
    import Gtk
    import GtkBackend
  #endif

  // SwiftCrossUI writes a field again at each layout whose text is not the field's, and the caret
  // goes back to the start (#887). These two take the place of its own in the whole application, so
  // that none is without `FieldText`. The rest is the caller's: the binding given reads the model
  // itself, never a copy of it taken for a layout, which says the text of a moment ago.
  //
  // A field whose `FieldText` is kept elsewhere — the composer's, those of a session's creation —
  // is SwiftCrossUI's own.

  /// SwiftCrossUI's field of one line, never written over while it is typed in.
  struct TextField: SwiftCrossUI.View {
    private let placeholder: String
    private let text: SwiftCrossUI.Binding<String>
    private let created: (@MainActor @Sendable (NativeInput.Element) -> Void)?
    @SwiftCrossUI.State private var typed = FieldText()

    /// `created`: handed the native field once, when it is made.
    init(
      _ placeholder: String = "", text: SwiftCrossUI.Binding<String>,
      created: (@MainActor @Sendable (NativeInput.Element) -> Void)? = nil
    ) {
      self.placeholder = placeholder
      self.text = text
      self.created = created
    }

    var body: some SwiftCrossUI.View {
      let text = text
      let typed = typed
      let created = created
      SwiftCrossUI.TextField(
        placeholder,
        text: typed.binding(get: { text.wrappedValue }, set: { text.wrappedValue = $0 })
      )
      .inspect(.onCreate) { field in
        typed.follow(field)
        created?(field)
      }
    }
  }

  /// SwiftCrossUI's field of several lines, never written over while it is typed in.
  struct TextEditor: SwiftCrossUI.View {
    private let text: SwiftCrossUI.Binding<String>
    private let updated: (@MainActor @Sendable (NativeInput.Element) -> Void)?
    @SwiftCrossUI.State private var typed = FieldText()
    /// How many times the model's text was put in the field, each asking for a layout at its size.
    @SwiftCrossUI.State private var writes = 0

    /// `updated`: handed the native field when it is made, then each time it is drawn.
    init(
      text: SwiftCrossUI.Binding<String>,
      updated: (@MainActor @Sendable (NativeInput.Element) -> Void)? = nil
    ) {
      self.text = text
      self.updated = updated
    }

    var body: some SwiftCrossUI.View {
      let text = text
      let typed = typed
      let updated = updated
      let writes = $writes
      let _ = writes.wrappedValue
      SwiftCrossUI.TextEditor(
        text: typed.ownBinding(get: { text.wrappedValue }, set: { text.wrappedValue = $0 })
      )
      .inspect([.onCreate, .afterUpdate]) { field in
        if typed.element !== field {
          typed.follow(field)
          #if os(Linux)
            // Tab goes to the next control, as on Windows.
            gtk_text_view_set_accepts_tab(
              UnsafeMutableRawPointer(field.widgetPointer).assumingMemoryBound(
                to: GtkTextView.self), 0)
          #endif
        }
        if typed.showModel() { writes.wrappedValue += 1 }
        updated?(field)
      }
    }
  }
#endif
