#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeDesktopComposition

  #if os(Windows)
    import UWP
    import WinUI
    import WinUIBackend
    import WindowsFoundation
  #else
    import CGtk
    import Gtk
    import GtkBackend
  #endif

  struct SegmentedContent {
    var titles: [String]
    var selected: Int
    /// What is chosen, to a screen reader and as a tooltip.
    var name: String
    var choose: @MainActor (Int) -> Void
  }

  /// One of a few words, side by side in one control (#896): the one chosen is raised, as the columns
  /// of the sidebar. The accent stays the main action's.
  struct SegmentedChoice: SwiftCrossUI.View {
    @SwiftCrossUI.State private var latest: Latest<SegmentedContent>
    private let content: SegmentedContent

    init(
      _ titles: [String], selected: Int, name: String, choose: @escaping @MainActor (Int) -> Void
    ) {
      let content = SegmentedContent(
        titles: titles, selected: selected, name: name, choose: choose)
      self.content = content
      _latest = SwiftCrossUI.State(wrappedValue: Latest(content))
    }

    var body: some SwiftCrossUI.View {
      let _ = latest.value = content
      NativeSegmentedChoice(latest: latest)
    }
  }

  #if os(Windows)
    private struct NativeSegmentedChoice: WinUIElementRepresentable {
      @MainActor
      final class Coordinator {
        var buttons: [WinUI.ToggleButton] = []
        /// Their colours follow the scheme.
        let fill = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
        let stroke = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
        let words = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
      }

      let latest: Latest<SegmentedContent>

      func makeCoordinator() -> Coordinator { Coordinator() }

      func makeWinUIElement(context: Context) -> WinUI.StackPanel {
        let bar = WinUI.StackPanel()
        bar.orientation = .horizontal
        bar.spacing = 2
        bar.padding = WinUI.Thickness(left: 3, top: 3, right: 3, bottom: 3)
        bar.cornerRadius = WinUI.CornerRadius(
          topLeft: 6, topRight: 6, bottomRight: 6, bottomLeft: 6)
        let coordinator = context.coordinator
        let clear = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
        for (index, title) in latest.value.titles.enumerated() {
          let button = WinUI.ToggleButton()
          for state in ["", "PointerOver", "Pressed"] {
            _ = button.resources.insert("ToggleButtonBackgroundChecked" + state, coordinator.fill)
            _ = button.resources.insert(
              "ToggleButtonBorderBrushChecked" + state, coordinator.stroke)
            _ = button.resources.insert(
              "ToggleButtonForegroundChecked" + state, coordinator.words)
            _ = button.resources.insert("ToggleButtonBorderBrush" + state, clear)
          }
          _ = button.resources.insert("ToggleButtonBackground", clear)
          button.content = title
          button.padding = WinUI.Thickness(left: 14, top: 3, right: 14, bottom: 4)
          WinUI.AutomationProperties.setName(button, title)
          WinUI.ToolTipService.setToolTip(button, latest.value.name)
          button.click.addHandler { [latest, weak button] _, _ in
            MainActor.assumeIsolated {
              // The one chosen stays: a click turns its button off.
              button?.isChecked = true
              latest.value.choose(index)
            }
          }
          bar.children.append(button)
          coordinator.buttons.append(button)
        }
        return bar
      }

      func updateWinUIElement(_ bar: WinUI.StackPanel, context: Context) {
        let isDark = context.environment.colorScheme == .dark
        let isRaised = isDark && !DesktopDisplay.shared.increasedContrast
        let coordinator = context.coordinator
        bar.background = WinUI.SolidColorBrush(NativeLook.ink(isDark ? 15 : 12, isDark: isDark))
        coordinator.fill.color =
          isRaised ? NativeLook.ink(30, isDark: true) : NativeLook.color(.card, isDark: isDark)
        coordinator.stroke.color =
          isRaised ? NativeLook.ink(18, isDark: true) : NativeLook.strokeColor(isDark: isDark)
        coordinator.words.color = NativeLook.textColor(isDark: isDark)
        for (index, button) in coordinator.buttons.enumerated() {
          let isSelected = index == latest.value.selected
          if button.isChecked != isSelected { button.isChecked = isSelected }
        }
      }

      /// Each title's own size and its button's margins: WinUI measures a button not drawn yet
      /// without them.
      func sizeThatFits(
        _: ProposedViewSize, winUIElement _: WinUI.StackPanel, context _: Context
      ) -> ViewSize {
        var width = 6.0 + 2 * Double(max(latest.value.titles.count - 1, 0))
        var height = 0.0
        for title in latest.value.titles {
          let words = WinUI.TextBlock()
          words.text = title
          words.fontSize = 14
          try? words.measure(WindowsFoundation.Size(width: .infinity, height: .infinity))
          width += Double(words.desiredSize.width).rounded(.up) + 14 + 14 + 2
          height = max(height, Double(words.desiredSize.height).rounded(.up) + 3 + 4 + 2)
        }
        return ViewSize(width, height + 6)
      }
    }
  #else
    private struct NativeSegmentedChoice: GtkWidgetRepresentable {
      @MainActor
      final class Coordinator {
        var buttons: [WidgetPointer] = []
      }

      let latest: Latest<SegmentedContent>

      func makeCoordinator() -> Coordinator { Coordinator() }

      func makeGtkWidget(context: Context) -> Gtk.Widget {
        let bar: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 2)
        NativeLook.add("polyvibe-tabs", to: bar)
        NativeLook.add("polyvibe-choice", to: bar)
        for (index, title) in latest.value.titles.enumerated() {
          let button: WidgetPointer = gtk_toggle_button_new_with_label(title)
          gtk_widget_set_tooltip_text(button, latest.value.name)
          NativeAccessibility.setLabel(title, of: button)
          GtkSignals.onVoid(UnsafeMutableRawPointer(button), "clicked") { [latest] in
            // The one chosen stays: a click turns its button off.
            gtk_toggle_button_set_active(button.cast(GtkToggleButton.self), 1)
            latest.value.choose(index)
          }
          gtk_box_append(bar.cast(GtkBox.self), button)
          context.coordinator.buttons.append(button)
        }
        return Gtk.Widget(bar)
      }

      func updateGtkWidget(_: Gtk.Widget, context: Context) {
        for (index, widget) in context.coordinator.buttons.enumerated() {
          let button = widget.cast(GtkToggleButton.self)
          let isSelected = index == latest.value.selected
          if (gtk_toggle_button_get_active(button) != 0) != isSelected {
            gtk_toggle_button_set_active(button, isSelected ? 1 : 0)
          }
        }
      }

      func sizeThatFits(
        _: ProposedViewSize, gtkWidget bar: Gtk.Widget, context _: Context
      ) -> ViewSize {
        var width: gint = 0
        var height: gint = 0
        gtk_widget_measure(
          bar.widgetPointer, GTK_ORIENTATION_HORIZONTAL, -1, nil, &width, nil, nil)
        gtk_widget_measure(
          bar.widgetPointer, GTK_ORIENTATION_VERTICAL, -1, nil, &height, nil, nil)
        return ViewSize(Double(width), Double(height))
      }
    }
  #endif
#endif
