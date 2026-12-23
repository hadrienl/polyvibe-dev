#if os(Linux) || os(Windows)
  import VibePresentation

  #if os(Windows)
    import WinUI
  #else
    import CGtk
    import Gtk
  #endif

  /// Gives the keyboard to the composer when the model asks for it (#504): a drawer put away, a
  /// panel's block closed, the conversation back in place of the agent's terminal.
  @MainActor
  final class ComposerFocus {
    /// The last field made; its place in the window is checked before it is given the keyboard.
    #if os(Windows)
      private var field: WinUI.TextBox?
    #else
      private weak var field: Gtk.Widget?
    #endif
    /// Which request is being honoured: a later one replaces it.
    private var request = 0

    #if os(Windows)
      func connect(_ field: WinUI.FrameworkElement) { self.field = field as? WinUI.TextBox }
    #else
      func connect(_ field: Gtk.Widget) { self.field = field }
    #endif

    /// Honours the model's request, once. As on the Mac, one that the composer cannot take — its
    /// agent stopped, an answer awaited — is dropped, and the keyboard stays where it is.
    func takePending(of model: ConversationModel, isShown: @escaping @MainActor () -> Bool) {
      guard model.takePendingFocusRequest(), model.acceptsInput else { return }
      request += 1
      focus(request, attempts: 20) { isShown() && model.acceptsInput }
    }

    /// The field may not be in the window yet, or still disabled: tried again for a second.
    private func focus(
      _ current: Int, attempts: Int, while isWanted: @escaping @MainActor () -> Bool
    ) {
      guard current == request, attempts > 0, isWanted() else { return }
      grab()
      guard !hasKeyboard else { return }
      NativeHooks.afterDelay(seconds: 0.05) { [weak self] in
        self?.focus(current, attempts: attempts - 1, while: isWanted)
      }
    }

    #if os(Windows)
      private func grab() {
        SpeechScreen.shared.field.useCaret()
        _ = try? field?.focus(.programmatic)
      }

      var hasKeyboard: Bool { field.map { $0.focusState != .unfocused } ?? false }
    #else
      private func grab() {
        guard let widget = field?.widgetPointer, gtk_widget_get_mapped(widget) != 0 else { return }
        SpeechScreen.shared.field.useCaret()
        gtk_widget_grab_focus(widget)
      }

      /// In its window: whether the window itself is in front does not matter.
      var hasKeyboard: Bool {
        guard let widget = field?.widgetPointer, gtk_widget_get_mapped(widget) != 0 else {
          return false
        }
        return gtk_widget_is_focus(widget) != 0
      }
    #endif
  }
#endif
