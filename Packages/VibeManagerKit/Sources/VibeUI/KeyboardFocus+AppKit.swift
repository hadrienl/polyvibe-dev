import AppKit
import VibePresentation

extension KeyboardFocus {
  /// The key window's first responder, given back to the key window.
  @MainActor public static var appKit: KeyboardFocus {
    KeyboardFocus(
      current: { owner(of: NSApp?.keyWindow?.firstResponder) },
      restore: { object in
        guard let responder = object as? NSResponder, let window = NSApp?.keyWindow else {
          return
        }
        window.makeFirstResponder(responder)
      })
  }

  /// A text field being edited holds the keyboard through the window's shared field editor, which
  /// the palette's own field takes over: the field is what gets the keyboard back.
  @MainActor static func owner(of responder: NSResponder?) -> NSResponder? {
    if let editor = responder as? NSTextView, editor.isFieldEditor,
      let field = editor.delegate as? NSView
    {
      return field
    }
    return responder
  }

}
