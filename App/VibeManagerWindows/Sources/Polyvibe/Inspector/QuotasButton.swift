#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation

  #if os(Linux)
    import CGtk
    import Gtk
  #else
    import WinUI
  #endif

  /// The button of every account's quota (#920), in the title bar on Windows and in GNOME's header
  /// bar, and its popover: the Mac's `QuotasToolbarButton`.
  @MainActor
  final class QuotasButton {
    /// The one in the window, for the interface proof.
    private(set) static weak var shown: QuotasButton?

    /// What is drawn again when it changes: the dial, and the colours of a contrast theme.
    private struct Look: Equatable {
      let button: AccountQuotasPane.Button?
      let increasedContrast: Bool
    }

    let button: NativeInput.Element
    let pane: AccountQuotasPane
    private let dial: QuotaDial
    private var state: InspectorWatch<Look>?
    private lazy var popover = LinesPopover(
      width: InspectorLine.quotasWidth, read: { [pane] in pane.lines },
      perform: { [weak self] in self?.perform($0) })

    private init(_ button: NativeInput.Element, dial: QuotaDial, model: AppModel) {
      self.button = button
      self.dial = dial
      pane = AccountQuotasPane(model: model)
      state = InspectorWatch({ [pane] in
        Look(
          button: pane.button, increasedContrast: DesktopDisplay.shared.increasedContrast)
      }) { [weak self] in
        if let shown = $0.button { self?.show(shown) }
      }
      // A window that came back since: the gauge says so by itself.
      NativeHooks.every(milliseconds: 60_000) { [weak self] in
        self?.state?.refresh()
        return self != nil
      }
      Self.shown = self
    }

    #if os(Linux)
      /// `nil` when usage is not composed.
      static func make(model: AppModel) -> QuotasButton? {
        guard model.usage != nil else { return nil }
        let dial = QuotaDial()
        let widget: WidgetPointer = gtk_button_new()
        gtk_button_set_child(widget.cast(GtkButton.self), dial.widget)
        let made = QuotasButton(Gtk.Widget(widget), dial: dial, model: model)
        GtkSignals.onVoid(UnsafeMutableRawPointer(widget), "clicked") { [weak made] in
          made?.toggle()
        }
        return made
      }

      /// The height of the screen the window is on, in points.
      private var screenHeight: Int? {
        guard let native = gtk_widget_get_native(button.widgetPointer),
          let surface = gtk_native_get_surface(native),
          let display = gdk_surface_get_display(surface),
          let monitor = gdk_display_get_monitor_at_surface(display, surface)
        else { return nil }
        var frame = GdkRectangle()
        gdk_monitor_get_geometry(monitor, &frame)
        return Int(frame.height)
      }

      /// What the button says, read from it.
      private var title: String {
        gtk_widget_get_tooltip_text(button.widgetPointer).map { String(cString: $0) } ?? ""
      }

      private func show(_ shown: AccountQuotasPane.Button) {
        dial.show(shown)
        gtk_widget_set_tooltip_text(button.widgetPointer, shown.help)
        NativeAccessibility.setLabel(shown.help, of: button.widgetPointer)
      }
    #else
      /// `nil` when usage is not composed. The title bar gives the button its size.
      static func make(_ button: WinUI.Button, model: AppModel) -> QuotasButton? {
        guard model.usage != nil else { return nil }
        let dial = QuotaDial()
        button.content = dial.element
        let made = QuotasButton(button, dial: dial, model: model)
        button.click.addHandler { [weak made] _, _ in
          MainActor.assumeIsolated { made?.toggle() }
        }
        return made
      }

      private var screenHeight: Int? { NativeHooks.workAreaInPoints()?.height }

      /// What the button says, read from it.
      private var title: String { WinUI.AutomationProperties.getName(button) ?? "" }

      func paint(isDark: Bool) { dial.paint(isDark: isDark) }

      private func show(_ shown: AccountQuotasPane.Button) {
        dial.show(shown)
        NativeAccessibility.setLabel(shown.help, of: button)
        WinUI.ToolTipService.setToolTip(button, shown.help)
      }
    #endif

    var isOpen: Bool { popover.isOpen }

    func toggle() {
      if popover.isOpen {
        popover.close()
        return
      }
      guard !popover.hasJustClosed else { return }
      pane.opened()
      popover.open(
        at: PopoverAnchor(element: button),
        maximumHeight: InspectorLine.quotasHeight(onScreen: screenHeight)
      ) { [pane] in pane.closed() }
    }

    private func perform(_ command: InspectorCommand) {
      guard let url = pane.perform(command) else { return }
      popover.close()
      let model = pane.model
      // Beside the session, or in the browser when no session is shown, as on the Mac.
      if model.isWebViewAvailable {
        model.openInWebView(url.absoluteString)
        // In front of the session where the two are in turn, or the page would open out of sight.
        model.showWebView()
      } else {
        ExternalOpening.open(url)
      }
    }

    // MARK: - The interface proof

    static var titleForProof: String { shown?.title ?? "" }

    /// The sentences of the popover, none while it is closed.
    static var captionsForProof: [String] {
      (shown?.popover.shown ?? []).compactMap {
        if case .caption(let words) = $0.kind { words } else { nil }
      }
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
