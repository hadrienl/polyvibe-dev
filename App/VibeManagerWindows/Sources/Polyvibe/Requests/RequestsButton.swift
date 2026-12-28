#if os(Linux) || os(Windows)
  import VibeDesktopComposition
  import VibePresentation

  #if os(Linux)
    import CGtk
    import Gtk
  #else
    import UWP
    import WinUI
    import WindowsFoundation
  #endif

  /// The button of the requests that wait while the sidebar is folded (#922). The Mac's opens the
  /// palette in a popover; here a press shows the palette where it is, the sidebar unfolded and the
  /// keyboard on its first card, as Alt+Shift+P does.
  @MainActor
  final class RequestsButton {
    /// The one in the window, for the interface proof.
    private static weak var shown: RequestsButton?

    let button: NativeInput.Element
    private var state: ModelWatch<RequestsButtonState>?

    #if os(Linux)
      private let words: WidgetPointer

      init(model: AppModel) {
        let widget: WidgetPointer = gtk_button_new()
        button = Gtk.Widget(widget)
        words = gtk_label_new("")
        // The count, at the end in most languages, is what a narrow window keeps.
        gtk_label_set_ellipsize(OpaquePointer(words), PANGO_ELLIPSIZE_MIDDLE)
        let image = NativeLook.image(.hand)
        let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)
        for part in [image, words] {
          NativeLook.add("polyvibe-warning", to: part)
          gtk_box_append(row.cast(GtkBox.self), part)
        }
        gtk_button_set_child(widget.cast(GtkButton.self), row)
        gtk_widget_set_visible(widget, 0)
        GtkSignals.onVoid(UnsafeMutableRawPointer(widget), "clicked") { [weak model] in
          model?.focusRequestPalette()
        }
        watch(model)
      }

      private func show(_ state: RequestsButtonState) {
        let widget = button.widgetPointer
        if state.isShown {
          gtk_label_set_text(OpaquePointer(words), state.title)
          gtk_widget_set_tooltip_text(widget, state.title)
          NativeAccessibility.setLabel(state.title, of: widget)
        }
        gtk_widget_set_visible(widget, state.isShown ? 1 : 0)
      }

      /// What the button says, read from it; empty while it is hidden.
      private var title: String {
        guard gtk_widget_get_mapped(button.widgetPointer) != 0 else { return "" }
        return gtk_label_get_text(OpaquePointer(words)).map { String(cString: $0) } ?? ""
      }
    #else
      /// The button without its words but the count, at most three digits, with its margin.
      static let compactWidth = 72.0

      private let native: WinUI.Button
      private let glyph = NativeLook.glyph(.hand)
      private let words = WinUI.TextBlock()
      private var current: RequestsButtonState?
      private var isCompact = false
      /// The width it takes in the title bar with all its words, none while it is hidden.
      private(set) var fullWidth = 0.0
      /// Called when that width changed: the title bar shares its room again.
      var resized: @MainActor () -> Void = {}

      init(_ native: WinUI.Button, model: AppModel) {
        self.native = native
        button = native
        words.verticalAlignment = .center
        let row = WinUI.StackPanel()
        row.orientation = .horizontal
        row.spacing = 6
        row.children.append(glyph)
        row.children.append(words)
        native.content = row
        native.height = 36
        native.padding = WinUI.Thickness(left: 10, top: 0, right: 10, bottom: 0)
        native.verticalAlignment = .center
        native.visibility = .collapsed
        native.click.addHandler { [weak model] _, _ in
          MainActor.assumeIsolated { model?.focusRequestPalette() }
        }
        watch(model)
      }

      var isShown: Bool { current?.isShown ?? false }

      private func show(_ state: RequestsButtonState) {
        current = state
        if state.isShown {
          NativeAccessibility.setLabel(state.title, of: native)
          WinUI.ToolTipService.setToolTip(native, state.title)
          fullWidth = Self.width(of: state.title) + 46
        } else {
          fullWidth = 0
        }
        write()
        native.visibility = state.isShown ? .visible : .collapsed
        resized()
      }

      /// Its count alone, where its words would push the other buttons away.
      func setCompact(_ isCompact: Bool) {
        guard self.isCompact != isCompact else { return }
        self.isCompact = isCompact
        write()
      }

      private func write() {
        guard let current, current.isShown else { return }
        words.text = isCompact ? String(current.count) : current.title
      }

      /// The words alone: the icon, the padding and the margin are the rest.
      private static func width(of title: String) -> Double {
        let ruler = WinUI.TextBlock()
        ruler.text = title
        try? ruler.measure(WindowsFoundation.Size(width: .infinity, height: .infinity))
        return Double(ruler.desiredSize.width.rounded(.up))
      }

      func paint(isDark: Bool) {
        let brush = WinUI.SolidColorBrush(NativePalette.color(.warning, isDark: isDark))
        glyph.foreground = brush
        words.foreground = brush
      }

      /// What the button is called, read from it; empty while it is hidden.
      private var title: String {
        guard native.visibility == .visible else { return "" }
        return WinUI.AutomationProperties.getName(native) ?? ""
      }
    #endif

    private func watch(_ model: AppModel) {
      state = ModelWatch({ RequestsButtonState(model) }) { [weak self] in self?.show($0) }
      Self.shown = self
    }

    // MARK: - The interface proof

    static var titleForProof: String { shown?.title ?? "" }

    /// Where a script clicks to press it.
    static func pointForProof(in window: NativeWindow?) -> [Double] {
      guard let window, let shown, !shown.title.isEmpty,
        let place = NativeDrawerTab.point(of: shown.button, x: 0.5, y: 0.5)
      else { return [] }
      return NativeDrawerTab.pointer(at: place, in: window)
    }
  }
#endif
