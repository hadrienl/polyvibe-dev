#if os(Linux)
  import CConversationText
  import CGtk
  import Foundation
  import Gtk
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
  import VibePresentation
  import VibeDomain

  /// The overview beside the conversation on Linux (#903): the picture `OverviewDrawing` paints,
  /// under the button of the moments' kinds. A scale lies over it, seen by nobody: it is what Tab
  /// stops at and what Orca reads and sets, and it lets the pointer through.
  @MainActor
  final class GtkOverviewBand: ConversationOverviewBand {
    /// Put over the messages, on their right.
    let widget: WidgetPointer
    /// The moments under the pointer, beside the band; over the messages too.
    let preview: WidgetPointer
    /// The messages give up some of their width, or take it back.
    var placed: (ConversationOverviewLayout.Placement?) -> Void = { _ in }

    private unowned let driver: ConversationOverviewDriver
    private let drawing: WidgetPointer
    let target: Gtk.Widget
    private let scale: WidgetPointer
    private let filterButton: WidgetPointer
    private let kinds: WidgetPointer
    private var theme = ConversationTheme.desktop(isDark: false)
    private var width = 0.0
    private var isHovered = false
    private var isDragged = false
    private(set) var isFocused = false
    private var isSettingValue = false
    private var isFillingKinds = false
    private var press = (x: 0.0, y: 0.0)
    private(set) var frame: (top: Double, height: Double)?
    private(set) var progress = 1.0
    private(set) var iconPlaces: [Double] = []
    private(set) var previewCount = 0
    private(set) var drawingCount = 0

    init(driver: ConversationOverviewDriver) {
      self.driver = driver
      drawing = polyvibe_overview_new().assumingMemoryBound(to: GtkWidget.self)
      target = Gtk.Widget(drawing)
      scale = polyvibe_overview_scale_new().assumingMemoryBound(to: GtkWidget.self)
      widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
      filterButton = gtk_menu_button_new()
      kinds = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)
      preview = gtk_box_new(GTK_ORIENTATION_VERTICAL, 7)

      gtk_menu_button_set_icon_name(
        OpaquePointer(filterButton), NativeLook.name(of: .filter))
      gtk_menu_button_set_has_frame(OpaquePointer(filterButton), 0)
      gtk_widget_set_tooltip_text(filterButton, MomentLook.filters)
      NativeAccessibility.setLabel(MomentLook.filters, of: filterButton)
      NativeLook.add("polyvibe-overview-filter", to: filterButton)
      gtk_widget_set_halign(filterButton, GTK_ALIGN_CENTER)
      gtk_widget_set_size_request(
        filterButton, -1, Int32(ConversationOverviewDriver.filterHeight))
      if let popover = gtk_popover_new() {
        gtk_popover_set_child(popover.cast(GtkPopover.self), kinds)
        gtk_menu_button_set_popover(OpaquePointer(filterButton), popover)
      }
      gtk_box_append(widget.cast(GtkBox.self), filterButton)

      gtk_widget_set_vexpand(drawing, 1)
      gtk_widget_set_hexpand(drawing, 1)
      gtk_widget_set_opacity(scale, 0)
      gtk_widget_set_can_target(scale, 0)
      NativeAccessibility.setLabel(ConversationOverviewDriver.accessibleName, of: scale)
      let layers: WidgetPointer = gtk_overlay_new()
      gtk_overlay_set_child(OpaquePointer(layers), drawing)
      gtk_overlay_add_overlay(OpaquePointer(layers), scale)
      gtk_box_append(widget.cast(GtkBox.self), layers)
      gtk_widget_set_halign(widget, GTK_ALIGN_END)
      gtk_widget_set_visible(widget, 0)

      NativeLook.add("polyvibe-overview-preview", to: preview)
      gtk_widget_set_halign(preview, GTK_ALIGN_END)
      gtk_widget_set_valign(preview, GTK_ALIGN_START)
      gtk_widget_set_can_target(preview, 0)
      gtk_widget_set_visible(preview, 0)
      connectSignals()
    }

    func applyTheme(_ theme: ConversationTheme) {
      self.theme = theme
      polyvibe_overview_style(
        """
        .polyvibe-overview-preview { background: \(theme.surface.hex); color: \(theme.text.hex);
          border: 1px solid \(theme.border.hex); border-radius: 8px; padding: 8px 11px; }
        .polyvibe-overview-preview .heading { color: \(theme.secondaryText.hex);
          font-size: 0.86em; font-weight: 600; }
        .polyvibe-overview-filter > button { color: \(theme.secondaryText.hex); min-height: 20px;
          padding: 2px 8px; }
        button.polyvibe-way-to-end { background: \(theme.raised.hex); color: \(theme.text.hex);
          border: 1px solid \(theme.border.hex); border-radius: 14px; min-width: 26px;
          min-height: 26px; padding: 0; font-weight: 600; box-shadow: 0 2px 6px rgba(0,0,0,0.2); }
        button.polyvibe-way-to-end.words { padding: 0 12px; }
        button.polyvibe-way-to-end:hover { background: \(theme.surface.hex); }
        """)
      showLook()
    }

    // MARK: - What the driver shows

    func place(_ placement: ConversationOverviewLayout.Placement?) {
      width = placement?.width ?? 0
      gtk_widget_set_size_request(widget, Int32(width), -1)
      gtk_widget_set_visible(widget, placement == nil ? 0 : 1)
      if placement == nil { showPreview(nil) }
      placed(placement)
    }

    func show(_ picture: OverviewDrawing) {
      drawingCount += 1
      let scale = Double(gtk_widget_get_scale_factor(drawing))
      let size = picture.pixelSize(scale: scale)
      picture.pixels(scale: scale).withUnsafeBufferPointer {
        polyvibe_overview_picture(
          UnsafeMutableRawPointer(drawing), $0.baseAddress, Int32(size.width), Int32(size.height))
      }
      iconPlaces = picture.icons.map(\.y)
      var names: [UnsafeMutablePointer<CChar>?] = []
      defer { names.forEach { free($0) } }
      let icons = picture.icons.map { icon in
        let name = strdup(NativeLook.name(of: MomentLook.symbol(of: icon.moment)))
        names.append(name)
        return PolyvibeOverviewIcon(
          y: icon.y, name: name.map { UnsafePointer($0) }, count: Int32(icon.count),
          color: MomentLook.color(of: icon.moment, theme: theme).packed)
      }
      icons.withUnsafeBufferPointer {
        polyvibe_overview_icons(
          UnsafeMutableRawPointer(drawing), $0.baseAddress, UInt(icons.count))
      }
    }

    func showFrame(_ frame: (top: Double, height: Double)?, progress: Double, isDragged: Bool) {
      let wasDragged = self.isDragged
      (self.frame, self.progress, self.isDragged) = (frame, progress, isDragged)
      drawFrame()
      if wasDragged != isDragged { showLook() }
      isSettingValue = true
      gtk_range_set_value(scale.cast(GtkRange.self), (progress * 100).rounded())
      isSettingValue = false
    }

    private func drawFrame() {
      let isLit = isHovered || isDragged || isFocused
      polyvibe_overview_frame(
        UnsafeMutableRawPointer(drawing), frame?.top ?? 0, frame?.height ?? 0,
        theme.text.faded(isLit ? 0.22 : 0.14).packed)
    }

    private func showLook() {
      let isLit = isHovered || isDragged || isFocused || DesktopDisplay.shared.increasedContrast
      polyvibe_overview_look(
        UnsafeMutableRawPointer(drawing), theme.border.packed, theme.secondaryText.packed,
        isLit ? 1 : 0.55, isFocused ? theme.accent.packed : 0)
      drawFrame()
    }

    func showPreview(_ shown: OverviewPreview?) {
      while let child = gtk_widget_get_first_child(preview) {
        gtk_box_remove(preview.cast(GtkBox.self), child)
      }
      previewCount = shown?.items.count ?? 0
      guard let shown else { return gtk_widget_set_visible(preview, 0) }
      for item in shown.items {
        let lines: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)
        gtk_box_append(
          lines.cast(GtkBox.self), Self.label(MomentLook.heading(of: item), lines: 1, "heading"))
        let words = MomentLook.label(of: item)
        if !words.isEmpty {
          gtk_box_append(lines.cast(GtkBox.self), Self.label(words, lines: 3))
        }
        if let answer = MomentLook.answer(of: item) {
          gtk_box_append(lines.cast(GtkBox.self), Self.label(answer, lines: 2, "heading"))
        }
        gtk_box_append(preview.cast(GtkBox.self), lines)
      }
      if shown.more > 0 {
        gtk_box_append(
          preview.cast(GtkBox.self),
          Self.label("+\(shown.more.formatted(.number.locale(.interface)))", lines: 1, "heading"))
      }
      gtk_widget_set_visible(preview, 1)
      // Level with its icon, and whole on the page.
      var height: Int32 = 0
      // Measured with its margins: the place of the one before would count.
      gtk_widget_set_margin_top(preview, 0)
      gtk_widget_measure(preview, GTK_ORIENTATION_VERTICAL, -1, nil, &height, nil, nil)
      let pane = Double(gtk_widget_get_height(widget))
      let middle = ConversationOverviewDriver.filterHeight + shown.y
      let top = max(min(middle - Double(height) / 2, pane - Double(height) - 8), 8)
      gtk_widget_set_margin_top(preview, Int32(top))
      gtk_widget_set_margin_end(preview, Int32(width) + 8)
    }

    private static func label(_ text: String, lines: Int32, _ style: String? = nil)
      -> WidgetPointer
    {
      let label: WidgetPointer = gtk_label_new(text)
      let native = OpaquePointer(label)
      gtk_label_set_xalign(native, 0)
      gtk_label_set_wrap(native, 1)
      gtk_label_set_wrap_mode(native, PANGO_WRAP_WORD_CHAR)
      gtk_label_set_lines(native, lines)
      gtk_label_set_ellipsize(native, PANGO_ELLIPSIZE_END)
      gtk_label_set_max_width_chars(native, 38)
      if let style { NativeLook.add(style, to: label) }
      return label
    }

    // MARK: - The kinds of moments

    func filtersChanged() {
      // Made as they open: they count what the conversation holds then.
      guard gtk_widget_get_mapped(kinds) != 0 else { return }
      fillKinds()
    }

    private func fillKinds() {
      guard !isFillingKinds else { return }
      isFillingKinds = true
      defer { isFillingKinds = false }
      let filters = driver.filters
      // The same boxes when they are there: the one just clicked keeps the keyboard.
      var child = gtk_widget_get_first_child(kinds)
      if child == nil {
        for filter in filters {
          let check: WidgetPointer = gtk_check_button_new()
          Signal.on(UnsafeMutableRawPointer(check), "toggled") { [weak self] in
            guard let self, !self.isFillingKinds else { return }
            self.driver.setShown(
              gtk_check_button_get_active(check.cast(GtkCheckButton.self)) != 0, filter.kind)
          }
          gtk_box_append(kinds.cast(GtkBox.self), check)
        }
        let all: WidgetPointer = gtk_button_new_with_label(MomentLook.showAll)
        Signal.on(UnsafeMutableRawPointer(all), "clicked") { [weak self] in
          guard let self else { return }
          for filter in self.driver.filters where !filter.isShown {
            self.driver.setShown(true, filter.kind)
          }
        }
        gtk_box_append(kinds.cast(GtkBox.self), all)
        child = gtk_widget_get_first_child(kinds)
      }
      for filter in filters {
        guard let check = child else { break }
        gtk_check_button_set_label(check.cast(GtkCheckButton.self), MomentLook.name(of: filter))
        gtk_check_button_set_active(check.cast(GtkCheckButton.self), filter.isShown ? 1 : 0)
        child = gtk_widget_get_next_sibling(check)
      }
      if let all = child {
        gtk_widget_set_sensitive(all, filters.contains { !$0.isShown } ? 1 : 0)
      }
    }

    // MARK: - The pointer and the keyboard

    private func connectSignals() {
      if let drag = gtk_gesture_drag_new() {
        let raw = UnsafeMutableRawPointer(drag)
        GtkSignals.onPoint(raw, "drag-begin") { [weak self] x, y in
          guard let self else { return }
          self.press = (x, y)
          self.driver.pressed(at: CGPoint(x: x, y: y))
        }
        GtkSignals.onPoint(raw, "drag-update") { [weak self] x, y in
          guard let self else { return }
          self.driver.moved(to: CGPoint(x: self.press.x + x, y: self.press.y + y))
        }
        // Also when the press is taken away: `drag-end` follows a gesture cancelled.
        GtkSignals.onPoint(raw, "drag-end") { [weak self] _, _ in self?.driver.released() }
        gtk_widget_add_controller(drawing, drag)
      }
      if let motion = gtk_event_controller_motion_new() {
        let raw = UnsafeMutableRawPointer(motion)
        GtkSignals.onPoint(raw, "enter") { [weak self] x, y in self?.hovered(x, y) }
        GtkSignals.onPoint(raw, "motion") { [weak self] x, y in self?.hovered(x, y) }
        GtkSignals.onVoid(raw, "leave") { [weak self] in
          guard let self else { return }
          self.isHovered = false
          _ = self.driver.hovered(at: nil)
          self.showLook()
        }
        gtk_widget_add_controller(drawing, motion)
      }
      let flags = GTK_EVENT_CONTROLLER_SCROLL_VERTICAL
      if let wheel = gtk_event_controller_scroll_new(flags) {
        GtkSignals.onScroll(UnsafeMutableRawPointer(wheel), "scroll") { [weak self] _, y in
          // A notch, or a touchpad's points.
          let isNotch = gtk_event_controller_scroll_get_unit(wheel) == GDK_SCROLL_UNIT_WHEEL
          self?.driver.page?.scroll(
            by: y * (isNotch ? 1.5 * ConversationOverviewDriver.lineStep : 1))
          return true
        }
        gtk_widget_add_controller(widget, wheel)
      }
      if let keys = gtk_event_controller_key_new() {
        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        GtkSignals.onKey(UnsafeMutableRawPointer(keys), "key-pressed") {
          [weak self] symbol, _, state in
          let modifiers =
            GDK_SHIFT_MASK.rawValue | GDK_CONTROL_MASK.rawValue | GDK_ALT_MASK.rawValue
          guard state.rawValue & modifiers == 0, let key = Self.key(symbol) else { return false }
          self?.driver.press(key)
          return true
        }
        gtk_widget_add_controller(scale, keys)
      }
      if let focus = gtk_event_controller_focus_new() {
        let raw = UnsafeMutableRawPointer(focus)
        GtkSignals.onVoid(raw, "enter") { [weak self] in self?.focused(true) }
        GtkSignals.onVoid(raw, "leave") { [weak self] in self?.focused(false) }
        gtk_widget_add_controller(scale, focus)
      }
      GtkSignals.onVoid(UnsafeMutableRawPointer(scale), "value-changed") { [weak self] in
        guard let self, !self.isSettingValue else { return }
        self.driver.go(toProgress: gtk_range_get_value(self.scale.cast(GtkRange.self)) / 100)
      }
      GtkSignals.onVoid(UnsafeMutableRawPointer(kinds), "map") { [weak self] in
        guard let self else { return }
        self.fillKinds()
        // The menu is in the button: the button's tooltip would open over it.
        gtk_widget_set_has_tooltip(self.filterButton, 0)
      }
      GtkSignals.onVoid(UnsafeMutableRawPointer(kinds), "unmap") { [weak self] in
        guard let self else { return }
        gtk_widget_set_has_tooltip(self.filterButton, 1)
      }
      Signal.onNotify(UnsafeMutableRawPointer(drawing), "scale-factor") { [weak self] in
        self?.driver.scaleChanged()
      }
      // Empty, the popover would open with the size of nothing.
      NativeHooks.afterIdle { [weak self] in self?.fillKinds() }
    }

    private static func key(_ symbol: UInt32) -> ConversationOverviewDriver.Key? {
      switch Int32(bitPattern: symbol) {
      case GDK_KEY_Up, GDK_KEY_KP_Up: .up
      case GDK_KEY_Down, GDK_KEY_KP_Down: .down
      case GDK_KEY_Page_Up, GDK_KEY_KP_Page_Up: .pageUp
      case GDK_KEY_Page_Down, GDK_KEY_KP_Page_Down: .pageDown
      case GDK_KEY_Home, GDK_KEY_KP_Home: .home
      case GDK_KEY_End, GDK_KEY_KP_End: .end
      default: nil
      }
    }

    private func hovered(_ x: Double, _ y: Double) {
      let isLink = driver.hovered(at: CGPoint(x: x, y: y))
      gtk_widget_set_cursor_from_name(drawing, isLink ? "pointer" : "default")
      guard !isHovered else { return }
      isHovered = true
      showLook()
    }

    private func focused(_ isFocused: Bool) {
      self.isFocused = isFocused
      showLook()
    }

    /// The boxes of the menu while it is open, "Show All" left out: for the interface's proof.
    var kindCount: Int {
      guard gtk_widget_get_mapped(kinds) != 0 else { return 0 }
      var (count, child) = (0, gtk_widget_get_first_child(kinds))
      while let one = child {
        count += 1
        child = gtk_widget_get_next_sibling(one)
      }
      return max(count - 1, 0)
    }
    /// For the interface's proof.
    func takeKeyboard() { gtk_widget_grab_focus(scale) }
  }

  extension ThemeColor {
    /// 0xRRGGBBAA, as this module's C takes it.
    var packed: UInt32 {
      func byte(_ value: Double) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
      return byte(red) << 24 | byte(green) << 16 | byte(blue) << 8 | byte(opacity)
    }
  }
#endif
