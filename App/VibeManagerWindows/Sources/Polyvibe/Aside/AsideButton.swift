#if os(Linux) || os(Windows)
  import VibeDesktopComposition
  import VibePresentation

  #if os(Linux)
    import CGtk
    import Gtk
  #elseif os(Windows)
    import UWP
    import WinUI
  #endif

  /// The button of the session's aside (#921), in the title bar on Windows and in GNOME's header bar:
  /// the Mac's `AsideToolbarButton`. The aside opens under it.
  @MainActor
  final class AsideButton {
    /// The one in the window, for the interface proof.
    private static weak var shown: AsideButton?

    let button: NativeInput.Element
    private var state: InspectorWatch<AsidePane.Button>?

    #if os(Linux)
      private let icon: WidgetPointer
      private let dot: WidgetPointer

      init(screen: AsideScreen) {
        let widget: WidgetPointer = gtk_button_new()
        icon = NativeLook.image(.aside)
        dot = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)
        // Past the icon's corner, as on the Mac.
        gtk_widget_set_size_request(icon, 20, 20)
        NativeLook.add("polyvibe-dot", to: dot)
        gtk_widget_set_halign(dot, GTK_ALIGN_END)
        gtk_widget_set_valign(dot, GTK_ALIGN_START)
        let overlay: WidgetPointer = gtk_overlay_new()
        gtk_overlay_set_child(OpaquePointer(overlay), icon)
        gtk_overlay_add_overlay(OpaquePointer(overlay), dot)
        gtk_widget_set_halign(overlay, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(overlay, GTK_ALIGN_CENTER)
        gtk_button_set_child(widget.cast(GtkButton.self), overlay)
        button = Gtk.Widget(widget)
        GtkSignals.onVoid(UnsafeMutableRawPointer(widget), "clicked") { [pane = screen.pane] in
          pane.toggle()
        }
        follow(screen)
      }

      private func show(_ state: AsidePane.Button) {
        let widget = button.widgetPointer
        gtk_image_set_from_icon_name(
          OpaquePointer(icon), NativeLook.name(of: state.exists ? .asideShown : .aside))
        gtk_widget_set_visible(dot, state.hasNewAnswer ? 1 : 0)
        gtk_widget_set_tooltip_text(widget, state.tooltip)
        NativeAccessibility.setLabel(state.title, of: widget)
        // After the tooltip, which GTK makes the description: why it cannot be pressed.
        NativeAccessibility.setText(
          state.tooltip == state.title ? state.spokenState : state.tooltip,
          GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, of: widget)
        gtk_widget_set_sensitive(widget, state.isEnabled ? 1 : 0)
      }

      private var isEnabled: Bool { gtk_widget_get_sensitive(button.widgetPointer) != 0 }
    #else
      private let picture = AsidePicture()
      /// Around the button: WinUI shows no tooltip on a disabled one, whose place this then gets.
      private let slot: WinUI.Grid

      /// The title bar gives the button its size.
      init(_ button: WinUI.Button, in slot: WinUI.Grid, screen: AsideScreen) {
        self.button = button
        self.slot = slot
        slot.background = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
        slot.children.append(button)
        button.content = picture.element
        button.click.addHandler { [pane = screen.pane] _, _ in
          MainActor.assumeIsolated { pane.toggle() }
        }
        follow(screen)
      }

      func paint(isDark: Bool) { picture.paint(isDark: isDark) }

      private func show(_ state: AsidePane.Button) {
        NativeAccessibility.setLabel(state.title, of: button)
        WinUI.AutomationProperties.setItemStatus(button, state.spokenState)
        WinUI.AutomationProperties.setHelpText(
          button, state.tooltip == state.title ? "" : state.tooltip)
        WinUI.ToolTipService.setToolTip(slot, state.tooltip)
        picture.show(isFilled: state.exists, isMarked: state.hasNewAnswer)
        (button as? WinUI.Button)?.isEnabled = state.isEnabled
        // It has a colour of its own, which WinUI does not fade.
        picture.element.opacity = state.isEnabled ? 1 : 0.4
      }

      private var isEnabled: Bool { (button as? WinUI.Button)?.isEnabled ?? false }
    #endif

    private func follow(_ screen: AsideScreen) {
      screen.anchor = button
      state = InspectorWatch({ [pane = screen.pane] in pane.button }) { [weak self] in
        self?.show($0)
        self?.drawn = $0
      }
      Self.shown = self
    }

    // MARK: - The interface proof

    private var drawn: AsidePane.Button?

    /// What the button shows: whether it can be pressed, is filled, has its dot.
    static var stateForProof: [String] {
      guard let shown, let drawn = shown.drawn else { return [] }
      return [
        shown.isEnabled ? "enabled" : "disabled", drawn.exists ? "filled" : "outline",
        drawn.hasNewAnswer ? "marked" : "bare", drawn.tooltip,
      ]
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
