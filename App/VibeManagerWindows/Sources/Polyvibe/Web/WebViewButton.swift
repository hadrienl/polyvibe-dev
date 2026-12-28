#if os(Linux) || os(Windows)
  import VibeDesktopComposition
  import VibePresentation

  #if os(Linux)
    import CGtk
    import Gtk
  #elseif os(Windows)
    import WinUI
  #endif

  /// The button that shows and hides the web view (#918), in the title bar on Windows and in
  /// GNOME's header bar. It follows the model by itself, whoever changes the web view.
  @MainActor
  final class WebViewButton {
    /// The one in the window, for the interface proof.
    private static weak var shown: WebViewButton?

    let button: NativeInput.Element
    private var state: ModelWatch<WebViewButtonState>?

    init(_ button: NativeInput.Element, shell: Shell) {
      self.button = button
      let model = shell.environment.appModel
      state = ModelWatch({ WebViewButtonState(model) }) { [weak self] in self?.show($0) }
      Self.shown = self
    }

    #if os(Linux)
      static func make(shell: Shell) -> WebViewButton {
        let model = shell.environment.appModel
        let widget = NativeLook.toolButton(.web, title: WebViewButtonState(model).title) {
          model.toggleWebView()
        }
        return WebViewButton(Gtk.Widget(widget), shell: shell)
      }

      private func show(_ state: WebViewButtonState) {
        let widget = button.widgetPointer
        gtk_widget_set_tooltip_text(widget, state.tooltip)
        NativeAccessibility.setLabel(state.title, of: widget)
        // After the tooltip, which GTK makes the description.
        NativeAccessibility.setText(
          state.spokenState, GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, of: widget)
        gtk_widget_set_sensitive(widget, state.isEnabled ? 1 : 0)
      }

      /// What the button says and whether it can be pressed, read from it.
      private var reading: (title: String, isEnabled: Bool) {
        let widget = button.widgetPointer
        return (
          gtk_widget_get_tooltip_text(widget).map { String(cString: $0) } ?? "",
          gtk_widget_get_sensitive(widget) != 0
        )
      }
    #else
      private func show(_ state: WebViewButtonState) {
        NativeAccessibility.setLabel(state.title, of: button)
        WinUI.AutomationProperties.setItemStatus(button, state.spokenState)
        WinUI.ToolTipService.setToolTip(button, state.tooltip)
        guard let control = button as? WinUI.Button else { return }
        control.isEnabled = state.isEnabled
        // Its glyph has a colour of its own, which WinUI does not fade.
        (control.content as? WinUI.TextBlock)?.opacity = state.isEnabled ? 1 : 0.4
      }

      /// What the button says and whether it can be pressed, read from it.
      private var reading: (title: String, isEnabled: Bool) {
        (
          WinUI.AutomationProperties.getName(button) ?? "",
          (button as? WinUI.Button)?.isEnabled ?? false
        )
      }
    #endif

    /// The button's name, empty while it cannot be pressed.
    static var titleForProof: String {
      guard let reading = shown?.reading, reading.isEnabled else { return "" }
      return reading.title
    }

    /// Where a script clicks to press it.
    static func pointForProof(in window: NativeWindow?) -> [Double] {
      guard let window, let button = shown?.button,
        let place = NativeDrawerTab.point(of: button, x: 0.5, y: 0.5)
      else { return [] }
      return NativeDrawerTab.pointer(at: place, in: window)
    }
  }
#endif
