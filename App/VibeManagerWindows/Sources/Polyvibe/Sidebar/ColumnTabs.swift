#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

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

  struct ColumnTabsContent {
    var tabs: [SidebarColumnTab]
    var choose: @MainActor (SessionTaskStatus) -> Void
  }

  /// The columns of the sidebar (#881): an icon and a count over a name, each as wide as its name
  /// asks: in equal shares, the longest one was cut. Native toggle buttons, whose content
  /// SwiftCrossUI's can only make a line of text, cut in most languages.
  struct ColumnTabs: SwiftCrossUI.View {
    @SwiftCrossUI.State private var latest: Latest<ColumnTabsContent>
    private let content: ColumnTabsContent

    init(_ tabs: [SidebarColumnTab], choose: @escaping @MainActor (SessionTaskStatus) -> Void) {
      let content = ColumnTabsContent(tabs: tabs, choose: choose)
      self.content = content
      _latest = SwiftCrossUI.State(wrappedValue: Latest(content))
    }

    var body: some SwiftCrossUI.View {
      let _ = latest.value = content
      NativeColumnTabs(latest: latest)
    }
  }

  #if os(Windows)
    private struct NativeColumnTabs: WinUIElementRepresentable {
      @MainActor
      final class Tab {
        let button = WinUI.ToggleButton()
        let glyph: WinUI.TextBlock
        let count = WinUI.TextBlock()
        let title = WinUI.TextBlock()
        let width = WinUI.ColumnDefinition()
        var share = 0.0
        /// The button turned on: a card, not WinUI's accent, which is the main action's. Their
        /// colours follow the scheme.
        let fill = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
        let stroke = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))

        init(_ column: SessionTaskStatus) {
          glyph = NativeLook.glyph(Symbol(column), size: 14)
          let clear = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
          for state in ["", "PointerOver", "Pressed"] {
            _ = button.resources.insert("ToggleButtonBackgroundChecked" + state, fill)
            _ = button.resources.insert("ToggleButtonBorderBrushChecked" + state, stroke)
            _ = button.resources.insert("ToggleButtonBorderBrush" + state, clear)
          }
          _ = button.resources.insert("ToggleButtonBackground", clear)
          let top = WinUI.StackPanel()
          top.orientation = .horizontal
          top.spacing = 5
          top.horizontalAlignment = .center
          top.children.append(glyph)
          top.children.append(count)
          title.fontSize = 11
          title.textTrimming = .characterEllipsis
          title.horizontalAlignment = .center
          let content = WinUI.StackPanel()
          content.spacing = 1
          content.children.append(top)
          content.children.append(title)
          button.content = content
          button.horizontalAlignment = .stretch
          button.padding = WinUI.Thickness(left: 2, top: 5, right: 2, bottom: 5)
        }
      }

      @MainActor
      final class Coordinator {
        var tabs: [Tab] = []
        let count = WinUI.TextBlock()
        let title = WinUI.TextBlock()
      }

      let latest: Latest<ColumnTabsContent>

      func makeCoordinator() -> Coordinator { Coordinator() }

      func makeWinUIElement(context: Context) -> WinUI.Grid {
        let grid = WinUI.Grid()
        grid.columnSpacing = 2
        // One control in four parts, as Windows' own segmented ones.
        grid.padding = WinUI.Thickness(left: 3, top: 3, right: 3, bottom: 3)
        grid.cornerRadius = WinUI.CornerRadius(
          topLeft: 6, topRight: 6, bottomRight: 6, bottomLeft: 6)
        for (index, tab) in latest.value.tabs.enumerated() {
          let made = Tab(tab.column)
          made.width.width = WinUI.GridLength(value: 1, gridUnitType: .star)
          grid.columnDefinitions.append(made.width)
          made.button.click.addHandler { [latest, weak button = made.button] _, _ in
            MainActor.assumeIsolated {
              // The column on screen stays: a click turns its button off.
              button?.isChecked = true
              guard latest.value.tabs.indices.contains(index) else { return }
              latest.value.choose(latest.value.tabs[index].column)
            }
          }
          WinUI.Grid.setColumn(made.button, Int32(index))
          grid.children.append(made.button)
          context.coordinator.tabs.append(made)
        }
        ColumnTabsProof.askedFirst = nil
        ColumnTabsProof.drawn = { [weak coordinator = context.coordinator] in
          (coordinator?.tabs ?? []).map { ($0.button, $0.title) }
        }
        return grid
      }

      func updateWinUIElement(_ grid: WinUI.Grid, context: Context) {
        let isDark = context.environment.colorScheme == .dark
        grid.background = WinUI.SolidColorBrush(NativeLook.ink(isDark ? 15 : 12, isDark: isDark))
        for (tab, native) in zip(latest.value.tabs, context.coordinator.tabs) {
          native.count.text = String(tab.count)
          native.count.fontWeight = UWP.FontWeight(weight: tab.needsAttention ? 700 : 400)
          native.title.text = tab.title
          if native.button.isChecked != tab.isSelected { native.button.isChecked = tab.isSelected }
          native.glyph.foreground = WinUI.SolidColorBrush(
            NativeLook.color(
              DesktopPalette.tint(
                of: tab.column, isDark: isDark,
                increasedContrast: DesktopDisplay.shared.increasedContrast)))
          native.count.foreground = WinUI.SolidColorBrush(
            NativeLook.color(tab.needsAttention ? .warning : .primary, isDark: isDark))
          native.title.foreground = WinUI.SolidColorBrush(
            NativeLook.color(tab.isSelected ? .primary : .secondary, isDark: isDark))
          native.title.fontWeight = UWP.FontWeight(weight: tab.isSelected ? 600 : 400)
          // In the dark, a card is hardly lighter than the bar: the one chosen could not be told.
          let isRaised = isDark && !DesktopDisplay.shared.increasedContrast
          native.fill.color =
            isRaised ? NativeLook.ink(30, isDark: true) : NativeLook.color(.card, isDark: isDark)
          native.stroke.color =
            isRaised ? NativeLook.ink(18, isDark: true) : NativeLook.strokeColor(isDark: isDark)
          let widest = WindowsFoundation.Size(width: .infinity, height: .infinity)
          try? native.title.measure(widest)
          let share = Double(max(native.title.desiredSize.width, 24)) + 10
          if native.share != share {
            native.share = share
            native.width.width = WinUI.GridLength(value: share, gridUnitType: .star)
          }
          WinUI.AutomationProperties.setName(native.button, tab.accessibilityLabel)
          WinUI.ToolTipService.setToolTip(native.button, tab.title)
        }
      }

      /// The higher of what WinUI says and of the two lines with all that is around them: it
      /// measures a button not drawn yet without its padding and its border, and the names under the
      /// counts were cut until something else had the sidebar laid out again.
      func sizeThatFits(
        _ proposal: ProposedViewSize, winUIElement grid: WinUI.Grid, context: Context
      ) -> ViewSize {
        let width = proposal.width ?? Double(Look.sidebarWidth)
        try? grid.measure(WindowsFoundation.Size(width: Float(width), height: .infinity))
        let coordinator = context.coordinator
        coordinator.title.fontSize = 11
        var (count, title) = (0.0, 0.0)
        for tab in latest.value.tabs {
          count = max(count, Self.height(of: String(tab.count), in: coordinator.count))
          title = max(title, Self.height(of: tab.title, in: coordinator.title))
        }
        // The space between the lines, the button's padding and border, the bar's padding; and what
        // these gain once each is rounded to the pixels of a screen at 125, 150 or 175 %.
        let lines = count + 1 + title + 10 + 2 + 6 + 2
        let height = max(Double(grid.desiredSize.height).rounded(.up), lines)
        if ColumnTabsProof.askedFirst == nil { ColumnTabsProof.askedFirst = height }
        return ViewSize(width, height)
      }

      private static func height(of text: String, in ruler: WinUI.TextBlock) -> Double {
        ruler.text = text
        try? ruler.measure(WindowsFoundation.Size(width: .infinity, height: .infinity))
        return Double(ruler.desiredSize.height).rounded(.up)
      }
    }

    /// Whether the columns' names are whole, for the interface proof (#896).
    @MainActor
    enum ColumnTabsProof {
      /// The height asked for before anything was drawn: what a user sees until the next layout.
      static var askedFirst: Double?
      static var drawn: () -> [(button: WinUI.ToggleButton, title: WinUI.TextBlock)] = { [] }

      /// The names drawn, the height the bar should have been given, and the least room there is
      /// under a name in its button: its padding, unless the name is cut.
      static var reading: [String: Any] {
        var titles: [String] = []
        var (needed, room) = (0.0, Double.infinity)
        for (button, title) in drawn() {
          guard let top = NativeDrawerTab.point(of: button, x: 0, y: 0)?.y,
            let bottom = NativeDrawerTab.point(of: button, x: 0, y: 1)?.y,
            let end = NativeDrawerTab.point(of: title, x: 0, y: 1)?.y
          else { return [:] }
          titles.append(title.text)
          needed = max(needed, end - top + 5 + 1 + 6)
          room = min(room, bottom - end)
        }
        guard !titles.isEmpty else { return [:] }
        return [
          "titles": titles, "asked": askedFirst ?? 0, "needed": needed, "room": room,
          "scale": drawn().first?.button.xamlRoot?.rasterizationScale ?? 0,
        ]
      }
    }
  #else
    private struct NativeColumnTabs: GtkWidgetRepresentable {
      @MainActor
      final class Tab {
        let button: WidgetPointer = gtk_toggle_button_new()
        let image: WidgetPointer
        let count: WidgetPointer = gtk_label_new("")
        let title: WidgetPointer = gtk_label_new("")

        init(_ column: SessionTaskStatus) {
          image = NativeLook.image(Symbol(column))
          let top: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 5)
          gtk_widget_set_halign(top, GTK_ALIGN_CENTER)
          gtk_box_append(top.cast(GtkBox.self), image)
          gtk_box_append(top.cast(GtkBox.self), count)
          gtk_label_set_ellipsize(OpaquePointer(title), PANGO_ELLIPSIZE_END)
          NativeLook.add("caption", to: title)
          let content: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 1)
          gtk_box_append(content.cast(GtkBox.self), top)
          gtk_box_append(content.cast(GtkBox.self), title)
          gtk_button_set_child(button.cast(GtkButton.self), content)
        }
      }

      @MainActor
      final class Coordinator {
        var tabs: [Tab] = []
      }

      let latest: Latest<ColumnTabsContent>

      func makeCoordinator() -> Coordinator { Coordinator() }

      func makeGtkWidget(context: Context) -> Gtk.Widget {
        let box: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 2)
        NativeLook.add("polyvibe-tabs", to: box)
        for (index, tab) in latest.value.tabs.enumerated() {
          let made = Tab(tab.column)
          let button = made.button
          gtk_widget_set_hexpand(button, 1)
          GtkSignals.onVoid(UnsafeMutableRawPointer(button), "clicked") { [latest] in
            // The column on screen stays: a click turns its button off.
            gtk_toggle_button_set_active(button.cast(GtkToggleButton.self), 1)
            guard latest.value.tabs.indices.contains(index) else { return }
            latest.value.choose(latest.value.tabs[index].column)
          }
          gtk_box_append(box.cast(GtkBox.self), button)
          context.coordinator.tabs.append(made)
        }
        return Gtk.Widget(box)
      }

      func updateGtkWidget(_: Gtk.Widget, context: Context) {
        for (tab, native) in zip(latest.value.tabs, context.coordinator.tabs) {
          gtk_label_set_text(OpaquePointer(native.count), String(tab.count))
          gtk_label_set_text(OpaquePointer(native.title), tab.title)
          NativeLook.add(DesktopPalette.tintClass(of: tab.column), to: native.image)
          if tab.needsAttention {
            NativeLook.add("warning", to: native.count)
          } else {
            gtk_widget_remove_css_class(native.count, "warning")
          }
          let button = native.button.cast(GtkToggleButton.self)
          if (gtk_toggle_button_get_active(button) != 0) != tab.isSelected {
            gtk_toggle_button_set_active(button, tab.isSelected ? 1 : 0)
          }
          gtk_widget_set_tooltip_text(native.button, tab.title)
          NativeAccessibility.setLabel(tab.accessibilityLabel, of: native.button)
        }
      }

      func sizeThatFits(
        _ proposal: ProposedViewSize, gtkWidget box: Gtk.Widget, context _: Context
      ) -> ViewSize {
        var height: gint = 0
        gtk_widget_measure(
          box.widgetPointer, GTK_ORIENTATION_VERTICAL, -1, nil, &height, nil, nil)
        return ViewSize(proposal.width ?? Double(Look.sidebarWidth), Double(max(height, 44)))
      }
    }
  #endif
#endif
