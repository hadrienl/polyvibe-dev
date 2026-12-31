#if os(Linux)
  import CConversationText
  import CGtk
  import Gtk

  /// The keyboard asked for a field of the draft, held under GTK for a second once the field is on
  /// screen (#960). The view is made after the model has changed, later still on a machine at work:
  /// asked once, the keyboard went to the field of the draft before, which had left the window. GTK
  /// may also move it once it has drawn, when the view that had it goes away.
  ///
  /// It is given up as soon as the user goes elsewhere: a click, Tab, or a shortcut.
  @MainActor
  final class DraftKeyboard {
    /// How long it is held: the interface proof makes it longer, to act meanwhile.
    var seconds = 1.0
    private(set) var isHeld = false
    private var request = 0

    private static let interval = 0.05
    /// How long the field is waited for.
    private static let patience = 10.0

    /// Listens to what the user does in the window.
    func follow(_ window: NativeWindow) {
      polyvibe_moves_connect(
        UnsafeMutableRawPointer(window.widgetPointer),
        { context in
          guard let context else { return }
          let keyboard = Unmanaged<DraftKeyboard>.fromOpaque(context).takeUnretainedValue()
          MainActor.assumeIsolated { keyboard.release() }
        },
        Unmanaged.passRetained(self).toOpaque(),
        { context in
          if let context { Unmanaged<DraftKeyboard>.fromOpaque(context).release() }
        })
    }

    static func isMapped(_ field: NativeInput.Element) -> Bool {
      gtk_widget_get_mapped(field.widgetPointer) != 0
    }

    func release() {
      request += 1
      isHeld = false
    }

    /// `field` is read each time: the view may be made again meanwhile.
    func hold(
      _ field: @escaping @MainActor () -> NativeInput.Element?,
      while isWanted: @escaping @MainActor () -> Bool
    ) {
      release()
      isHeld = true
      let current = request
      var waits = Int(Self.patience / Self.interval)
      var checks = Int(seconds / Self.interval)
      NativeHooks.every(milliseconds: UInt32(Self.interval * 1_000)) { [weak self] in
        guard let self, self.request == current else { return false }
        guard isWanted(), waits > 0, checks > 0 else {
          self.release()
          return false
        }
        guard let field = field(), gtk_widget_get_mapped(field.widgetPointer) != 0 else {
          waits -= 1
          return true
        }
        if !NativeInput.hasFocus(field) { NativeInput.focus(field) }
        checks -= 1
        return true
      }
    }
  }
#endif
