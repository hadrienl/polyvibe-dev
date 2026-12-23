#if os(Linux)
  import CGtk
  import CTerminalAccessible
  import Foundation
  import Gtk
  import SwiftTerm
  import VibeApplication
  import VibeTerminalReading
  import VibeTerminalScreen

  /// The terminal drawn by GTK 4 (#503): a `GtkDrawingArea` that Cairo and Pango paint from the
  /// frame `TerminalScreen` reads out, and GTK's event controllers for the keyboard, the input
  /// method, the mouse, the wheel and the focus. Everything but the drawing and the translation of
  /// GTK's events is `TerminalScreen`'s, which the Windows view shares.
  ///
  /// Each character is drawn at its own cell, so that the grid holds whatever width the font gives
  /// a CJK character, an emoji or a combining mark; a run of plain ASCII is shaped at once, its
  /// pitch set to the cell by letter spacing. GTK hands the drawing function a Cairo context at the
  /// window's scale: text is drawn at 200 % with the font's own outlines, not stretched.
  @MainActor
  final class LinuxTerminalView {
    let area: Gtk.DrawingArea
    let model: any TerminalViewSource
    var screen: TerminalScreen { model.screen }

    /// Each frame drawn: how long its drawing took, in seconds.
    var onDraw: ((Double) -> Void)?

    private var font: OpaquePointer
    private var cellWidth = 8.0
    private var cellHeight = 16.0
    private var baselineAdvance = 0.0
    private var asciiSpacing: Int32 = 0
    private var measuredFor: Double = 0
    /// The dots per inch of the desktop's text, which larger text raises (#500).
    private var resolution: Double = 96
    private let imContext: UnsafeMutablePointer<GtkIMContext>
    private var preedit = ""
    private var pressedKeys: Set<UInt32> = []
    private var buttonDown = false
    private var scrollRemainder = 0.0
    private let linkClicks = TerminalLinkClicks()
    /// The cursor's blinking, at GTK's rhythm (#744).
    let blink = TerminalCursorBlink()
    /// Changes of the cursor's phase, as Windows counts them, and the slowest drawing of one
    /// alone, in seconds.
    private(set) var blinkPhases = 0
    private(set) var slowestBlinkDraw = 0.0
    /// The screen drawn last without its cursor, as Cairo's commands, and its frame: a change of
    /// the cursor's phase replays it and draws the cursor alone, without reading the screen nor
    /// shaping its text again. GTK draws a drawing area whole, so this is what a phase costs.
    private var drawn:
      (surface: OpaquePointer, frame: TerminalFrame, width: Int32, height: Int32, scale: Double)?
    /// Whether the next drawing is only the cursor's phase changing; GTK draws the area on its
    /// own too — a new size, a new style —, and those draw it whole.
    private var drawsPhaseOnly = false
    /// The text Orca reads (#744): the history then the screen, as VoiceOver reads it on the Mac,
    /// given to the drawing area, whose class implements `GtkAccessibleText`, change by change.
    let accessibleText: TerminalAccessibleMirror
    /// What a screen reader calls the terminal.
    var accessibleName = "Terminal" {
      didSet {
        guard accessibleName != oldValue else { return }
        Self.setAccessibleLabel(of: area.widgetPointer, to: accessibleName)
      }
    }

    init(model: any TerminalViewSource) {
      self.model = model
      // A drawing area whose class implements GTK's accessible text (CTerminalAccessible).
      area = Gtk.DrawingArea(
        polyvibe_terminal_area_new().assumingMemoryBound(to: GtkWidget.self))
      accessibleText = TerminalAccessibleMirror(screen: model.screen)
      font = pango_font_description_from_string("Monospace 11")
      imContext = gtk_im_multicontext_new()
      let widget = area.widgetPointer
      gtk_widget_set_focusable(widget, 1)
      gtk_widget_set_hexpand(widget, 1)
      gtk_widget_set_vexpand(widget, 1)
      gtk_widget_set_cursor_from_name(widget, "text")
      Self.setAccessibleLabel(of: widget, to: accessibleName)
      linkClicks.interval = { Self.doubleClickInterval(widget) }
      // GTK's main loop does not run the main actor's tasks: the wait is GLib's.
      linkClicks.schedule = { delay, work in NativeHooks.afterDelay(seconds: delay.seconds, work) }

      area.setDrawFunc { [weak self] cairo, width, height in
        MainActor.assumeIsolated { self?.draw(cairo, width: Int32(width), height: Int32(height)) }
      }
      // GTK's settings, read at each start: the user can change them while the window is open.
      blink.rhythm = {
        .gtk(
          blinks: Self.boolSetting(widget, "gtk-cursor-blink") ?? true,
          time: Self.intSetting(widget, "gtk-cursor-blink-time") ?? 1200,
          timeout: Self.intSetting(widget, "gtk-cursor-blink-timeout") ?? 10)
      }
      blink.schedule = { delay, work in NativeHooks.afterDelay(seconds: delay.seconds, work) }
      blink.onChange = { [weak self] _ in
        self?.blinkPhases += 1
        self?.blinkPhaseChanged()
      }
      model.requestDraw = { [weak self] in self?.setNeedsDisplay() }
      accessibleText.schedule = { delay, work in
        NativeHooks.afterDelay(seconds: delay.seconds, work)
      }
      accessibleText.onUpdate = { edits, caret in
        let raw = UnsafeMutableRawPointer(widget)
        for edit in edits {
          var inserted = edit.inserted
          inserted.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) {
              polyvibe_terminal_area_replace(
                raw, UInt32(edit.start), UInt32(edit.removed), $0.baseAddress, $0.count)
            }
          }
        }
        polyvibe_terminal_area_set_caret(raw, UInt32(caret))
      }
      connectSignals()
    }

    func setNeedsDisplay() {
      drawsWhole = true
      // What the view holds changed — what the input method composes, its focus —, not only the
      // screen: a phase asked for before is drawn with the rest.
      drawsPhaseOnly = false
      gtk_widget_queue_draw(area.widgetPointer)
      // Output, a key, a scroll: what a screen reader reads may have changed.
      accessibleText.screenChanged()
    }

    /// Whether a drawing of the whole screen is asked for: the cursor's phase is drawn with it.
    private var drawsWhole = true

    private func blinkPhaseChanged() {
      guard !drawsWhole, !isDrawing, gtk_widget_get_mapped(area.widgetPointer) != 0 else { return }
      drawsPhaseOnly = true
      gtk_widget_queue_draw(area.widgetPointer)
    }

    // MARK: - Cells

    /// The cell's size from the font: the width of a digit, rounded to whole pixels at the window's
    /// scale so that the grid's lines fall on pixels; the height of a line.
    private func measureCells() {
      let widget = area.widgetPointer
      let scale = Self.scale(of: widget)
      let context = gtk_widget_get_pango_context(widget)
      let asked = pango_cairo_context_get_resolution(context)
      let resolution = asked > 0 ? asked : 96
      guard scale != measuredFor || resolution != self.resolution else { return }
      let isChange = measuredFor != 0
      measuredFor = scale
      self.resolution = resolution
      currentScale = scale
      let metrics = pango_context_get_metrics(context, font, nil)
      defer { pango_font_metrics_unref(metrics) }
      let digit =
        Double(pango_font_metrics_get_approximate_digit_width(metrics)) / Double(PANGO_SCALE)
      let ascent = Double(pango_font_metrics_get_ascent(metrics)) / Double(PANGO_SCALE)
      let descent = Double(pango_font_metrics_get_descent(metrics)) / Double(PANGO_SCALE)
      let height = Double(pango_font_metrics_get_height(metrics)) / Double(PANGO_SCALE)
      cellWidth = max(1, (digit * scale).rounded() / scale)
      cellHeight = max(1, (max(height, ascent + descent) * scale).rounded(.up) / scale)
      baselineAdvance = digit
      asciiSpacing = Int32(((cellWidth - digit) * Double(PANGO_SCALE)).rounded())
      // Another monitor, or Wayland's fractional scale arriving late: the grid follows the cell.
      if isChange {
        let width = Int(gtk_widget_get_width(widget))
        let height = Int(gtk_widget_get_height(widget))
        if width > 0, height > 0 { regrid(width: width, height: height) }
      }
    }

    /// The window's scale, fractional on Wayland (125 %): cells are whole pixels at that scale, so
    /// that two backgrounds side by side leave no seam between them.
    private static func scale(of widget: UnsafeMutablePointer<GtkWidget>) -> Double {
      if let native = gtk_widget_get_native(widget), let surface = gtk_native_get_surface(native) {
        let scale = gdk_surface_get_scale(surface)
        if scale > 0 { return scale }
      }
      return Double(max(1, gtk_widget_get_scale_factor(widget)))
    }

    private(set) var currentScale = 1.0

    /// The cell under a point. A drag passes `clampsRows: false`: a row above or below the view
    /// scrolls the history, as on the Mac.
    private func cell(atX x: Double, y: Double, clampsRows: Bool = true) -> Position {
      let column = min(max(0, Int(x / cellWidth)), max(0, screen.terminal.cols - 1))
      let row = Int((y / cellHeight).rounded(.down))
      return Position(
        col: column, row: clampsRows ? min(max(0, row), max(0, screen.terminal.rows - 1)) : row)
    }

    private func resized(width: Int, height: Int) {
      measureCells()
      regrid(width: width, height: height)
    }

    private func regrid(width: Int, height: Int) {
      let columns = max(2, Int(Double(width) / cellWidth))
      let rows = max(1, Int(Double(height) / cellHeight))
      model.resize(columns: columns, rows: rows)
    }

    // MARK: - Drawing

    private func draw(_ cairo: OpaquePointer, width: Int32, height: Int32) {
      let began = ContinuousClock.now
      let phaseOnly = drawsPhaseOnly
      drawsPhaseOnly = false
      drawsWhole = false
      isDrawing = true
      defer { isDrawing = false }
      // A new scale or theme, which GTK draws on its own, changes the screen: drawn whole.
      measureCells()
      followTheme()
      if phaseOnly, !screen.needsDisplay, let drawn, drawn.width == width, drawn.height == height,
        drawn.scale == currentScale
      {
        cairo_set_source_surface(cairo, drawn.surface, 0, 0)
        cairo_paint(cairo)
        drawCursor(of: drawn.frame, on: cairo)
        slowestBlinkDraw = max(slowestBlinkDraw, (ContinuousClock.now - began).seconds)
        return
      }
      let frame = screen.frame()
      var bounds = cairo_rectangle_t(x: 0, y: 0, width: Double(width), height: Double(height))
      guard let surface = cairo_recording_surface_create(CAIRO_CONTENT_COLOR_ALPHA, &bounds)
      else { return }
      guard let content = cairo_create(surface) else {
        cairo_surface_destroy(surface)
        return
      }
      drawScreen(frame, on: content)
      cairo_destroy(content)
      if let previous = drawn { cairo_surface_destroy(previous.surface) }
      drawn = (surface, frame, width, height, currentScale)
      cairo_set_source_surface(cairo, surface, 0, 0)
      cairo_paint(cairo)
      // What the input method composes stands where the cursor is: no cursor then.
      blink.update(cursor: preedit.isEmpty ? frame.cursor : nil)
      drawCursor(of: frame, on: cairo)
      onDraw?((ContinuousClock.now - began).seconds)
    }

    /// On while a frame is drawn: the cursor's phase changing then is drawn with it.
    private var isDrawing = false

    /// The screen without its cursor: backgrounds, text, lines, and what the input method composes.
    private func drawScreen(_ frame: TerminalFrame, on cairo: OpaquePointer) {
      setColor(cairo, frame.background)
      cairo_paint(cairo)

      guard let layouts = StyleLayouts(cairo: cairo, font: font, resolution: resolution) else {
        return
      }
      defer { layouts.release() }

      for (row, runs) in frame.rows.enumerated() {
        let top = Double(row) * cellHeight
        for run in runs {
          let left = Double(run.column) * cellWidth
          let runWidth = Double(run.width) * cellWidth
          if let background = run.style.background {
            setColor(cairo, background)
            cairo_set_antialias(cairo, CAIRO_ANTIALIAS_NONE)
            cairo_rectangle(cairo, left, top, runWidth, cellHeight)
            cairo_fill(cairo)
            cairo_set_antialias(cairo, CAIRO_ANTIALIAS_DEFAULT)
          }
          drawText(of: run, top: top, layouts: layouts, cairo: cairo, color: run.style.foreground)
          drawLines(of: run, left: left, top: top, width: runWidth, cairo: cairo)
        }
      }
      if !preedit.isEmpty {
        // Where the program writes, shown or hidden: an ink-drawn program hides its cursor.
        let location = screen.terminal.getCursorLocation()
        drawPreedit(
          column: location.x, row: location.y, frame: frame, layouts: layouts, cairo: cairo)
      }
    }

    /// The cursor over the screen, in the phase it blinks to.
    private func drawCursor(of frame: TerminalFrame, on cairo: OpaquePointer) {
      guard preedit.isEmpty, let cursor = frame.cursor, blink.isShown,
        let layouts = StyleLayouts(cairo: cairo, font: font, resolution: resolution)
      else { return }
      defer { layouts.release() }
      drawCursor(cursor, frame: frame, layouts: layouts, cairo: cairo)
    }

    private func drawText(
      of run: TerminalRun, top: Double, layouts: StyleLayouts, cairo: OpaquePointer,
      color: TerminalRGB
    ) {
      guard !run.glyphs.isEmpty else { return }
      let layout = layouts.layout(bold: run.style.bold, italic: run.style.italic)
      setColor(cairo, color)
      // Plain ASCII, one cell each and side by side: shaped at once.
      var index = 0
      let glyphs = run.glyphs
      while index < glyphs.count {
        var end = index
        while end < glyphs.count, Self.isPlainASCII(glyphs[end]),
          glyphs[end].column == glyphs[index].column + (end - index)
        {
          end += 1
        }
        if end - index > 1 {
          let text = glyphs[index..<end].map(\.text).joined()
          layouts.setText(layout, text, spacing: asciiSpacing)
          cairo_move_to(cairo, Double(glyphs[index].column) * cellWidth, top)
          pango_cairo_show_layout(cairo, layout)
          index = end
          continue
        }
        let glyph = glyphs[index]
        if drawBoxCharacter(glyph, top: top, cairo: cairo) {
          index += 1
          continue
        }
        layouts.setText(layout, glyph.text, spacing: 0)
        var inkWidth: Int32 = 0
        var inkHeight: Int32 = 0
        pango_layout_get_pixel_size(layout, &inkWidth, &inkHeight)
        let cells = Double(glyph.width) * cellWidth
        // A glyph wider or narrower than its cells is centred in them; never spilled left.
        let offset = max(0, (cells - Double(inkWidth)) / 2)
        cairo_move_to(cairo, Double(glyph.column) * cellWidth + offset, top)
        pango_cairo_show_layout(cairo, layout)
        index += 1
      }
    }

    /// Lines and blocks drawn as the cell's own, as terminals draw them, so that they meet from
    /// one row to the next whatever the font's line height: ─ │ and their corners, crossings and
    /// tees, light and heavy, and the full and half blocks.
    private func drawBoxCharacter(_ glyph: TerminalGlyph, top: Double, cairo: OpaquePointer) -> Bool
    {
      guard let shape = TerminalBoxDrawing.shape(of: glyph) else { return false }
      let left = Double(glyph.column) * cellWidth
      let arms: (left: Int, right: Int, up: Int, down: Int)
      switch shape {
      case .block(let blockTop, let height):
        // A cell's edges stay where they are: at a fractional scale the cell is not whole pixels.
        let at = { (fraction: Double) in
          fraction == 0
            ? 0 : fraction == 1 ? self.cellHeight : (self.cellHeight * fraction).rounded()
        }
        let y = top + at(blockTop)
        let bottom = top + at(blockTop + height)
        cairo_rectangle(cairo, left, y, cellWidth, bottom - y)
        cairo_fill(cairo)
        return true
      case .lines(let toLeft, let toRight, let up, let down):
        arms = (toLeft, toRight, up, down)
      }
      let middleX = left + (cellWidth / 2).rounded(.down) + 0.5
      let middleY = top + (cellHeight / 2).rounded(.down) + 0.5
      let right = left + cellWidth
      let bottom = top + cellHeight
      func line(_ weight: Int, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
        guard weight > 0 else { return }
        cairo_set_line_width(cairo, weight == 2 ? 2 : 1)
        cairo_set_line_cap(cairo, CAIRO_LINE_CAP_SQUARE)
        cairo_move_to(cairo, x0, y0)
        cairo_line_to(cairo, x1, y1)
        cairo_stroke(cairo)
      }
      line(arms.left, left, middleY, middleX, middleY)
      line(arms.right, middleX, middleY, right, middleY)
      line(arms.up, middleX, top, middleX, middleY)
      line(arms.down, middleX, middleY, middleX, bottom)
      cairo_set_line_cap(cairo, CAIRO_LINE_CAP_BUTT)
      return true
    }

    isolated deinit {
      gtk_im_context_set_client_widget(imContext, nil)
      g_object_unref(UnsafeMutableRawPointer(imContext))
      pango_font_description_free(font)
      if let drawn { cairo_surface_destroy(drawn.surface) }
    }

    func focus() {
      gtk_widget_grab_focus(area.widgetPointer)
    }

    /// The theme is read from GTK at each frame (`followTheme`): SwiftCrossUI's colour scheme
    /// does not follow `GTK_THEME`.
    func follow(dark _: Bool) {
      setNeedsDisplay()
    }

    /// Light or dark as the theme is: GTK tells the colour of the widget's text, light on a dark
    /// theme. The Mac's view follows the system's appearance so.
    private func followTheme() {
      let dark = Self.isDark(area.widgetPointer)
      guard dark != isDark else { return }
      isDark = dark
      screen.setTheme(dark ? .dark : .light)
    }

    static func isDark(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
      var color = GdkRGBA()
      gtk_widget_get_color(widget, &color)
      let luminance =
        0.2126 * Double(color.red) + 0.7152 * Double(color.green)
        + 0.0722 * Double(color.blue)
      return luminance > 0.5
    }

    private var isDark: Bool?

    private static func isPlainASCII(_ glyph: TerminalGlyph) -> Bool {
      guard glyph.width == 1, glyph.text.utf8.count == 1, let byte = glyph.text.utf8.first else {
        return false
      }
      return byte >= 0x20 && byte < 0x7F
    }

    private func drawLines(
      of run: TerminalRun, left: Double, top: Double, width: Double, cairo: OpaquePointer
    ) {
      let style = run.style
      let underline = style.underline ?? (run.isLink ? .single : nil)
      if let underline {
        setColor(cairo, style.underlineColor ?? style.foreground)
        let y = top + cellHeight - 1.5
        cairo_set_line_width(cairo, 1)
        switch underline {
        case .single, .dotted, .dashed:
          if underline == .dotted { cairo_set_dash(cairo, [1, 2], 2, 0) }
          if underline == .dashed { cairo_set_dash(cairo, [3, 2], 2, 0) }
          cairo_move_to(cairo, left, y)
          cairo_line_to(cairo, left + width, y)
          cairo_stroke(cairo)
          cairo_set_dash(cairo, nil, 0, 0)
        case .double:
          for offset in [-2.0, 0.0] {
            cairo_move_to(cairo, left, y + offset)
            cairo_line_to(cairo, left + width, y + offset)
          }
          cairo_stroke(cairo)
        case .curly:
          cairo_move_to(cairo, left, y)
          var x = left
          var up = true
          while x < left + width {
            let next = min(x + 2, left + width)
            cairo_line_to(cairo, next, y + (up ? -1.5 : 0))
            up.toggle()
            x = next
          }
          cairo_stroke(cairo)
        }
      }
      if style.strikethrough {
        setColor(cairo, style.foreground)
        cairo_set_line_width(cairo, 1)
        let y = top + cellHeight / 2
        cairo_move_to(cairo, left, y)
        cairo_line_to(cairo, left + width, y)
        cairo_stroke(cairo)
      }
    }

    private func drawCursor(
      _ cursor: TerminalCursor, frame: TerminalFrame, layouts: StyleLayouts, cairo: OpaquePointer
    ) {
      let left = Double(cursor.column) * cellWidth
      let top = Double(cursor.row) * cellHeight
      let width = Double(cursor.glyph?.width ?? 1) * cellWidth
      setColor(cairo, cursor.color)
      if cursor.isHollow {
        cairo_set_line_width(cairo, 1)
        cairo_rectangle(cairo, left + 0.5, top + 0.5, width - 1, cellHeight - 1)
        cairo_stroke(cairo)
      } else {
        switch cursor.shape {
        case .block:
          cairo_rectangle(cairo, left, top, width, cellHeight)
          cairo_fill(cairo)
          if let glyph = cursor.glyph {
            let run = TerminalRun(
              column: glyph.column, width: glyph.width,
              style: TerminalCellStyle(foreground: frame.background), glyphs: [glyph],
              isLink: false)
            drawText(of: run, top: top, layouts: layouts, cairo: cairo, color: frame.background)
          }
        case .underline:
          cairo_rectangle(cairo, left, top + cellHeight - 2, width, 2)
          cairo_fill(cairo)
        case .bar:
          cairo_rectangle(cairo, left, top, 2, cellHeight)
          cairo_fill(cairo)
        }
      }
      updateInputMethodLocation(left: left, top: top)
    }

    /// What the input method composes, underlined where the program writes until it commits; its
    /// candidates are placed there.
    private func drawPreedit(
      column: Int, row: Int, frame: TerminalFrame, layouts: StyleLayouts, cairo: OpaquePointer
    ) {
      let left = Double(column) * cellWidth
      let top = Double(row) * cellHeight
      let layout = layouts.layout(bold: false, italic: false)
      layouts.setText(layout, preedit, spacing: 0)
      var textWidth: Int32 = 0
      var textHeight: Int32 = 0
      pango_layout_get_pixel_size(layout, &textWidth, &textHeight)
      setColor(cairo, frame.background)
      cairo_rectangle(cairo, left, top, Double(textWidth), cellHeight)
      cairo_fill(cairo)
      setColor(cairo, frame.foreground)
      cairo_move_to(cairo, left, top)
      pango_cairo_show_layout(cairo, layout)
      cairo_set_line_width(cairo, 1)
      cairo_move_to(cairo, left, top + cellHeight - 1.5)
      cairo_line_to(cairo, left + Double(textWidth), top + cellHeight - 1.5)
      cairo_stroke(cairo)
      updateInputMethodLocation(left: left, top: top)
    }

    private func updateInputMethodLocation(left: Double, top: Double) {
      var rectangle = GdkRectangle(
        x: Int32(left), y: Int32(top), width: Int32(cellWidth), height: Int32(cellHeight))
      gtk_im_context_set_cursor_location(imContext, &rectangle)
    }

    private func setColor(_ cairo: OpaquePointer, _ color: TerminalRGB) {
      cairo_set_source_rgb(
        cairo, Double(color.red) / 255, Double(color.green) / 255, Double(color.blue) / 255)
    }

    // MARK: - Events

    /// The widget can outlive its view by a moment, and send it more: a tab closed, a session that
    /// goes (#504).
    private func connectSignals() {
      let widget = area.widgetPointer
      guard let keys = gtk_event_controller_key_new(),
        let focus = gtk_event_controller_focus_new(),
        let click = gtk_gesture_click_new(),
        let motion = gtk_event_controller_motion_new(),
        let scroll = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL)
      else { return }
      let raw = UnsafeMutableRawPointer(widget)

      GtkSignals.onIntInt(raw, "resize") { [weak self] width, height in
        guard let self else { return }
        resized(width: width, height: height)
      }
      // The recorded screen goes with the widget's window, as the terminal's panel closes.
      GtkSignals.onVoid(raw, "unrealize") { [weak self] in
        guard let self else { return }
        if let drawn { cairo_surface_destroy(drawn.surface) }
        drawn = nil
      }

      keyController = keys
      GtkSignals.onKey(UnsafeMutableRawPointer(keys), "key-pressed") {
        [weak self] keyval, keycode, state in
        guard let self else { return false }
        return keyPressed(keyval: keyval, keycode: keycode, state: state)
      }
      GtkSignals.onKey(UnsafeMutableRawPointer(keys), "key-released") {
        [weak self] keyval, keycode, state in
        guard let self else { return false }
        keyReleased(keyval: keyval, keycode: keycode, state: state)
        return false
      }
      gtk_widget_add_controller(widget, keys)

      gtk_im_context_set_client_widget(imContext, widget)
      GtkSignals.onText(UnsafeMutableRawPointer(imContext), "commit") { [weak self] text in
        guard let self else { return }
        preedit = ""
        screen.insert(text: text)
        setNeedsDisplay()
      }
      GtkSignals.onVoid(UnsafeMutableRawPointer(imContext), "preedit-changed") { [weak self] in
        guard let self else { return }
        var text: UnsafeMutablePointer<CChar>?
        gtk_im_context_get_preedit_string(imContext, &text, nil, nil)
        preedit = text.map { String(cString: $0) } ?? ""
        g_free(text)
        setNeedsDisplay()
      }

      GtkSignals.onVoid(UnsafeMutableRawPointer(focus), "enter") { [weak self] in
        guard let self else { return }
        gtk_im_context_focus_in(imContext)
        screen.setFocused(true)
        model.focusChanged(true)
        setNeedsDisplay()
      }
      GtkSignals.onVoid(UnsafeMutableRawPointer(focus), "leave") { [weak self] in
        guard let self else { return }
        gtk_im_context_focus_out(imContext)
        screen.setFocused(false)
        model.focusChanged(false)
        // A key held as the focus left is never released here.
        pressedKeys.removeAll()
        setNeedsDisplay()
      }
      gtk_widget_add_controller(widget, focus)

      let clickController = click
      gtk_gesture_single_set_button(click, 0)
      GtkSignals.onPress(UnsafeMutableRawPointer(click), "pressed") { [weak self] count, x, y in
        guard let self else { return }
        pressed(count: count, x: x, y: y, gesture: clickController)
      }
      GtkSignals.onPress(UnsafeMutableRawPointer(click), "released") { [weak self] _, x, y in
        guard let self else { return }
        released(x: x, y: y, gesture: clickController)
      }
      gtk_widget_add_controller(widget, clickController)

      GtkSignals.onPoint(UnsafeMutableRawPointer(motion), "motion") { [weak self] x, y in
        guard let self else { return }
        moved(x: x, y: y, controller: motion)
      }
      GtkSignals.onVoid(UnsafeMutableRawPointer(motion), "leave") { [weak self] in
        guard let self else { return }
        screen.pointerMoved(to: nil)
        setNeedsDisplay()
      }
      gtk_widget_add_controller(widget, motion)

      GtkSignals.onScroll(UnsafeMutableRawPointer(scroll), "scroll") { [weak self] _, dy in
        guard let self else { return false }
        return scrolled(dy: dy, controller: scroll)
      }
      gtk_widget_add_controller(widget, scroll)
    }

    private static func modifiers(_ state: GdkModifierType) -> TerminalModifiers {
      var modifiers: TerminalModifiers = []
      if state.rawValue & GDK_SHIFT_MASK.rawValue != 0 { modifiers.insert(.shift) }
      if state.rawValue & GDK_CONTROL_MASK.rawValue != 0 { modifiers.insert(.control) }
      if state.rawValue & GDK_ALT_MASK.rawValue != 0 { modifiers.insert(.alt) }
      if state.rawValue & GDK_SUPER_MASK.rawValue != 0 { modifiers.insert(.super) }
      return modifiers
    }

    private func currentModifiers(_ controller: OpaquePointer) -> TerminalModifiers {
      Self.modifiers(gtk_event_controller_get_current_event_state(controller))
    }

    // MARK: Keys

    private func keyPressed(keyval: UInt32, keycode: UInt32, state: GdkModifierType) -> Bool {
      let modifiers = Self.modifiers(state)
      let isRepeat = !pressedKeys.insert(keycode).inserted
      blink.restart()

      // Copy and paste as the terminals of GNOME and KDE have them: with Shift, Ctrl's letters stay
      // the program's.
      if modifiers == [.control, .shift] {
        switch gdk_keyval_to_lower(keyval) {
        case UInt32(GDK_KEY_c):
          copySelection()
          return true
        case UInt32(GDK_KEY_v):
          pasteClipboard()
          return true
        default: break
        }
      }
      if modifiers == .shift, keyval == UInt32(GDK_KEY_Insert) {
        pasteClipboard()
        return true
      }

      if modifiers.subtracting(.shift) == .control,
        keyval == UInt32(GDK_KEY_Tab) || keyval == UInt32(GDK_KEY_ISO_Left_Tab),
        model.movesTab(backward: modifiers.contains(.shift))
      {
        return true
      }

      // The input method first, for what types text with no modifier but Shift: it composes,
      // and commits what the screen then inserts.
      let reportsAllKeys = screen.terminal.keyboardEnhancementFlags.contains(.reportAllKeys)
      if modifiers.isSubset(of: .shift), !reportsAllKeys || !preedit.isEmpty,
        let event = currentKeyEvent(), gtk_im_context_filter_keypress(imContext, event) != 0
      {
        return true
      }

      guard var key = Self.key(keyval: keyval) else { return false }
      // The character unshifted on the layout — `/` for ⇧/ —, as the keyboard protocol names keys.
      if case .character = key, let base = baseKeyval(keycode: keycode),
        case .character(let character)? = Self.key(keyval: base)
      {
        key = .character(character)
      }
      let unicode = gdk_keyval_to_unicode(keyval)
      let text = unicode >= 0x20 && unicode != 0x7F ? Unicode.Scalar(unicode).map(String.init) : nil
      let event = TerminalKeyEvent(
        key: key, modifiers: modifiers, text: text, isRepeat: isRepeat)
      let used = screen.key(event)
      if key == .escape, modifiers.isEmpty { model.escapeTyped() }
      setNeedsDisplay()
      return used
    }

    private func keyReleased(keyval: UInt32, keycode: UInt32, state: GdkModifierType) {
      pressedKeys.remove(keycode)
      if let event = currentKeyEvent() { _ = gtk_im_context_filter_keypress(imContext, event) }
      guard screen.terminal.keyboardEnhancementFlags.contains(.reportEvents),
        let key = Self.key(keyval: keyval)
      else { return }
      _ = screen.key(TerminalKeyEvent(key: key, modifiers: Self.modifiers(state), isRelease: true))
    }

    private var keyController: OpaquePointer?

    /// The key's symbol with no modifier, on the layout the event was typed in.
    private func baseKeyval(keycode: UInt32) -> UInt32? {
      guard let event = currentKeyEvent(), let display = gdk_event_get_display(event) else {
        return nil
      }
      var keyval: guint = 0
      let found = gdk_display_translate_key(
        display, keycode, GdkModifierType(rawValue: 0), Int32(gdk_key_event_get_layout(event)),
        &keyval, nil, nil, nil)
      return found != 0 ? keyval : nil
    }

    private func currentKeyEvent() -> OpaquePointer? {
      keyController.flatMap { gtk_event_controller_get_current_event($0) }
    }

    /// GDK's key symbol as the terminal names keys; nil for a key it does not know.
    static func key(keyval: UInt32) -> TerminalKeyEvent.Key? {
      switch Int32(bitPattern: keyval) {
      case GDK_KEY_Return, GDK_KEY_KP_Enter, GDK_KEY_ISO_Enter: return .enter
      case GDK_KEY_Tab, GDK_KEY_ISO_Left_Tab, GDK_KEY_KP_Tab: return .tab
      case GDK_KEY_BackSpace: return .backspace
      case GDK_KEY_Escape: return .escape
      case GDK_KEY_Insert, GDK_KEY_KP_Insert: return .insert
      case GDK_KEY_Delete, GDK_KEY_KP_Delete: return .delete
      case GDK_KEY_Home, GDK_KEY_KP_Home: return .home
      case GDK_KEY_End, GDK_KEY_KP_End: return .end
      case GDK_KEY_Page_Up, GDK_KEY_KP_Page_Up: return .pageUp
      case GDK_KEY_Page_Down, GDK_KEY_KP_Page_Down: return .pageDown
      case GDK_KEY_Up, GDK_KEY_KP_Up: return .up
      case GDK_KEY_Down, GDK_KEY_KP_Down: return .down
      case GDK_KEY_Left, GDK_KEY_KP_Left: return .left
      case GDK_KEY_Right, GDK_KEY_KP_Right: return .right
      case GDK_KEY_F1...GDK_KEY_F35:
        return .function(Int(Int32(bitPattern: keyval) - GDK_KEY_F1) + 1)
      case GDK_KEY_Shift_L, GDK_KEY_Shift_R: return .modifier(.shift)
      case GDK_KEY_Control_L, GDK_KEY_Control_R: return .modifier(.control)
      case GDK_KEY_Alt_L, GDK_KEY_Alt_R, GDK_KEY_Meta_L, GDK_KEY_Meta_R: return .modifier(.alt)
      case GDK_KEY_Super_L, GDK_KEY_Super_R: return .modifier(.super)
      default:
        // A key that types: its character unshifted, as the layout has it without Shift.
        let lower = gdk_keyval_to_lower(keyval)
        let unicode = gdk_keyval_to_unicode(lower)
        guard unicode >= 0x20, unicode != 0x7F, let scalar = Unicode.Scalar(unicode) else {
          return nil
        }
        return .character(Character(scalar))
      }
    }

    // MARK: Mouse

    private func pressed(count: Int, x: Double, y: Double, gesture controller: OpaquePointer) {
      gtk_widget_grab_focus(area.widgetPointer)
      linkClicks.pointerDown()
      buttonDown = true
      clickCountOfLastPress = count
      let button = Self.button(gtk_gesture_single_get_current_button(controller))
      if button == .middle, !screen.programFollowsMouse {
        pastePrimary()
        return
      }
      screen.pointerDown(
        at: cell(atX: x, y: y), pixel: (Int(x), Int(y)), button: button,
        modifiers: currentModifiers(controller), clickCount: count)
      setNeedsDisplay()
    }

    private func released(x: Double, y: Double, gesture controller: OpaquePointer) {
      buttonDown = false
      let button = Self.button(gtk_gesture_single_get_current_button(controller))
      let modifiers = currentModifiers(controller)
      let clickCount = clickCountOfLastPress
      let outcome = screen.pointerUp(
        at: cell(atX: x, y: y), pixel: (Int(x), Int(y)), button: button, modifiers: modifiers)
      if case .link(let url, let opensAtOnce) = outcome {
        linkClicks.linkClicked(clickCount: max(1, clickCount), command: opensAtOnce) {
          [model, alternate = modifiers.contains(.alt)] in
          guard !model.openLink(url, atOnce: opensAtOnce, alternate: alternate) else { return }
          Self.open(url)
        }
      }
      if let text = screen.selectedText { setPrimarySelection(text) }
      setNeedsDisplay()
    }

    private var clickCountOfLastPress = 1
    private var lastPointer = (x: 0.0, y: 0.0)

    private func moved(x: Double, y: Double, controller: OpaquePointer) {
      lastPointer = (x, y)
      let modifiers = currentModifiers(controller)
      if buttonDown {
        screen.pointerDragged(
          to: cell(atX: x, y: y, clampsRows: false), pixel: (Int(x), Int(y)), modifiers: modifiers)
      } else {
        screen.pointerMoved(to: cell(atX: x, y: y), pixel: (Int(x), Int(y)), modifiers: modifiers)
      }
      setNeedsDisplay()
    }

    private func scrolled(dy: Double, controller: OpaquePointer) -> Bool {
      // A wheel's notch is a delta of 1, three lines as GTK's own views scroll; a touchpad's
      // deltas are pixels under Wayland, a line a cell's height, as VTE reads them.
      if gtk_event_controller_scroll_get_unit(controller) == GDK_SCROLL_UNIT_SURFACE {
        scrollRemainder += dy / cellHeight
      } else {
        scrollRemainder += dy * 3
      }
      let lines = Int(scrollRemainder.rounded(.towardZero))
      guard lines != 0 else { return true }
      scrollRemainder -= Double(lines)
      let pointer = lastPointer
      screen.wheel(
        lines: lines, at: cell(atX: pointer.x, y: pointer.y),
        modifiers: currentModifiers(controller))
      setNeedsDisplay()
      return true
    }

    private static func button(_ number: UInt32) -> TerminalMouseButton {
      switch number {
      case 2: .middle
      case 3: .right
      default: .left
      }
    }

    // MARK: Clipboard

    private func copySelection() {
      guard let text = screen.selectedText, !text.isEmpty else { return }
      let clipboard = gtk_widget_get_clipboard(area.widgetPointer)
      gdk_clipboard_set_text(clipboard, text)
    }

    private func setPrimarySelection(_ text: String) {
      let primary = gtk_widget_get_primary_clipboard(area.widgetPointer)
      gdk_clipboard_set_text(primary, text)
    }

    private func pasteClipboard() {
      read(clipboard: gtk_widget_get_clipboard(area.widgetPointer))
    }

    private func pastePrimary() {
      read(clipboard: gtk_widget_get_primary_clipboard(area.widgetPointer))
    }

    private func read(clipboard: OpaquePointer?) {
      let box = Unmanaged.passRetained(
        PasteBox { [weak self] text in
          self?.screen.paste(text)
          self?.setNeedsDisplay()
        }
      ).toOpaque()
      gdk_clipboard_read_text_async(
        clipboard, nil,
        { source, result, data in
          guard let data else { return }
          let box = Unmanaged<PasteBox>.fromOpaque(data).takeRetainedValue()
          let text = gdk_clipboard_read_text_finish(OpaquePointer(source), result, nil)
          guard let text else { return }
          let string = String(cString: text)
          g_free(text)
          MainActor.assumeIsolated { box.paste(string) }
        },
        box)
    }

    /// Opens a link as the Mac does (`ExternalOpening`): a page or a mail address, nothing else.
    private static func open(_ url: String) {
      guard let address = URL(string: url), ExternalOpening.plan(for: address) != nil else {
        return
      }
      g_app_info_launch_default_for_uri(address.absoluteString, nil, nil)
    }

    /// GTK's `gtk-double-click-time`, the system's interval between the clicks of a double one.
    private static func doubleClickInterval(_ widget: UnsafeMutablePointer<GtkWidget>) -> Duration {
      .milliseconds(intSetting(widget, "gtk-double-click-time") ?? 400)
    }

    /// One of GTK's integer settings (`GtkSettings`), for the widget's display.
    private static func intSetting(_ widget: UnsafeMutablePointer<GtkWidget>, _ name: String)
      -> Int?
    {
      guard let settings = gtk_widget_get_settings(widget) else { return nil }
      var value = GValue()
      g_value_init(&value, GType(6 << 2))  // G_TYPE_INT
      defer { g_value_unset(&value) }
      g_object_get_property(
        UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self), name, &value)
      return Int(g_value_get_int(&value))
    }

    /// One of GTK's boolean settings (`GtkSettings`), for the widget's display.
    private static func boolSetting(_ widget: UnsafeMutablePointer<GtkWidget>, _ name: String)
      -> Bool?
    {
      guard let settings = gtk_widget_get_settings(widget) else { return nil }
      var value = GValue()
      g_value_init(&value, GType(5 << 2))  // G_TYPE_BOOLEAN
      defer { g_value_unset(&value) }
      g_object_get_property(
        UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self), name, &value)
      return g_value_get_boolean(&value) != 0
    }

    private static func setAccessibleLabel(
      of widget: UnsafeMutablePointer<GtkWidget>, to label: String
    ) {
      var property = GTK_ACCESSIBLE_PROPERTY_LABEL
      var value = GValue()
      g_value_init(&value, GType(16 << 2))  // G_TYPE_STRING
      defer { g_value_unset(&value) }
      g_value_set_string(&value, label)
      gtk_accessible_update_property_value(OpaquePointer(widget), 1, &property, &value)
    }
  }

  private final class PasteBox {
    let paste: @MainActor (String) -> Void
    init(_ paste: @escaping @MainActor (String) -> Void) { self.paste = paste }
  }

  /// The four faces a run is drawn in, each a Pango layout on the frame's Cairo context.
  @MainActor
  private struct StyleLayouts {
    let regular: OpaquePointer
    let bold: OpaquePointer
    let italic: OpaquePointer
    let boldItalic: OpaquePointer

    /// `resolution`: the one the cells were measured at. Cairo's own layouts know 96 only.
    init?(cairo: OpaquePointer, font: OpaquePointer, resolution: Double) {
      func make(weight: PangoWeight, style: PangoStyle) -> OpaquePointer? {
        guard let layout = pango_cairo_create_layout(cairo) else { return nil }
        pango_cairo_context_set_resolution(pango_layout_get_context(layout), resolution)
        pango_layout_context_changed(layout)
        let description = pango_font_description_copy(font)
        pango_font_description_set_weight(description, weight)
        pango_font_description_set_style(description, style)
        pango_layout_set_font_description(layout, description)
        pango_font_description_free(description)
        return layout
      }
      guard let regular = make(weight: PANGO_WEIGHT_NORMAL, style: PANGO_STYLE_NORMAL),
        let bold = make(weight: PANGO_WEIGHT_BOLD, style: PANGO_STYLE_NORMAL),
        let italic = make(weight: PANGO_WEIGHT_NORMAL, style: PANGO_STYLE_ITALIC),
        let boldItalic = make(weight: PANGO_WEIGHT_BOLD, style: PANGO_STYLE_ITALIC)
      else { return nil }
      self.regular = regular
      self.bold = bold
      self.italic = italic
      self.boldItalic = boldItalic
    }

    func layout(bold isBold: Bool, italic isItalic: Bool) -> OpaquePointer {
      switch (isBold, isItalic) {
      case (false, false): regular
      case (true, false): bold
      case (false, true): italic
      case (true, true): boldItalic
      }
    }

    func setText(_ layout: OpaquePointer, _ text: String, spacing: Int32) {
      pango_layout_set_text(layout, text, -1)
      let attributes = pango_attr_list_new()
      if spacing != 0 {
        pango_attr_list_insert(attributes, pango_attr_letter_spacing_new(spacing))
      }
      pango_layout_set_attributes(layout, attributes)
      pango_attr_list_unref(attributes)
    }

    func release() {
      for layout in [regular, bold, italic, boldItalic] {
        g_object_unref(UnsafeMutableRawPointer(layout))
      }
    }
  }
#endif
