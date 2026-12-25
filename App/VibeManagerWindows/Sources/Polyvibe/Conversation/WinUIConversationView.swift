#if os(Windows)
  import Foundation
  import UWP
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
  import VibePresentation
  import WinUI
  import WindowsFoundation

  /// The conversation on Windows (#495): one selectable `TextBlock` in a `ScrollViewer`. swift-winui
  /// does not project `RichTextBlock`; a `TextBlock` holds runs and hyperlinks, and a selection that
  /// runs across messages, copied with Ctrl+C. One element for the whole page: each XAML element
  /// costs (#763), a page of 60 blocks is one.
  ///
  /// A paragraph is its runs then a run holding a line break; an indent, leading em spaces; the
  /// bands behind code, diffs and the user's messages, text highlighters over their characters —
  /// behind the text only, not the whole width as on the Mac and Linux.
  @MainActor
  final class WinUIConversationView: ConversationTextView {
    /// The page: the theme's colour, its picture and the veil over it (#509), under the text.
    /// swift-winui 0.2.2 does not project `ImageBrush`: the picture is an `Image`, which fills the
    /// page keeping its proportions (`UniformToFill`) and is clipped to it, as the Mac's is.
    let page: WinUI.Grid
    let scrollViewer: WinUI.ScrollViewer
    private let backdrop: WinUI.Image
    private let veil: WinUI.Border
    /// Called with the action of a link clicked: a fold, an address, the earlier messages.
    var perform: (ConversationTextAction) -> Void = { _ in }
    /// Called when the reader scrolls to the top of the page.
    var reachedTop: () -> Void = {}

    private let block: WinUI.TextBlock
    private var blocks: [ConversationTextBlock] = []
    /// The inlines each block holds in the text block.
    private var inlineCounts: [Int] = []
    private var theme: ConversationTheme = .desktop(isDark: false)
    private var brushes: [String: WinUI.SolidColorBrush] = [:]
    private var isLoadingEarlier = false
    private var contrast: ModelWatch<Bool>?
    private let monospace = WinUI.FontFamily("Cascadia Mono, Consolas")
    private static let fontSize = 14.0

    init() {
      block = WinUI.TextBlock()
      block.isTextSelectionEnabled = true
      block.textWrapping = .wrap
      block.fontSize = Self.fontSize
      block.padding = WinUI.Thickness(left: 16, top: 16, right: 16, bottom: 16)
      scrollViewer = WinUI.ScrollViewer()
      // Not the text itself: a name given to a text block takes the place of its text for Narrator.
      NativeAccessibility.setLabel(ComposerWords.conversation, of: scrollViewer)
      scrollViewer.horizontalScrollBarVisibility = .disabled
      scrollViewer.verticalScrollBarVisibility = .auto
      scrollViewer.content = block
      backdrop = WinUI.Image()
      backdrop.stretch = .uniformToFill
      backdrop.isHitTestVisible = false
      veil = WinUI.Border()
      veil.isHitTestVisible = false
      page = WinUI.Grid()
      page.children.append(backdrop)
      page.children.append(veil)
      page.children.append(scrollViewer)
      // The first theme applied is often the one it starts with, which `applyTheme` skips.
      page.background = brush(theme.background)
      // A theme of the user's is the same in high contrast: the bands are not.
      contrast = ModelWatch({ DesktopDisplay.shared.increasedContrast }) { [weak self] _ in
        self?.updateHighlighters()
      }
      scrollViewer.viewChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.viewChanged() }
      }
    }

    // MARK: - Changes

    func apply(_ change: ConversationTextChange) {
      let wasAtEnd = isAtEnd
      let offset = scrollViewer.verticalOffset
      let extent = scrollViewer.extentHeight
      replace(change.range, with: change.blocks)
      updateHighlighters()
      try? block.updateLayout()
      // Another conversation opens on its end, wherever the reader was in the one before.
      if change.kind == .replaced || (wasAtEnd && change.kind != .start) {
        _ = try? scrollViewer.changeView(nil, Double(Int32.max), nil, true)
      } else if change.kind == .start {
        // What was added above the reader moves what they read down by as much.
        _ = try? scrollViewer.changeView(
          nil, max(offset + scrollViewer.extentHeight - extent, 0), nil, true)
      }
      if change.kind == .start {
        NativeHooks.afterIdle { [weak self] in self?.isLoadingEarlier = false }
      }
    }

    /// The session's theme, light or dark as the system is: its page, its picture under a veil of
    /// the page's colour, and the text written again in its colours and families.
    func applyTheme(_ theme: ConversationTheme) {
      guard theme != self.theme else { return }
      self.theme = theme
      brushes = [:]
      let color = theme.background
      page.background = brush(color)
      if let image = theme.backdrop.localImage {
        backdrop.source = WinUI.BitmapImage(WindowsFoundation.Uri(image.absoluteString))
        veil.background = brush(
          ThemeColor(
            red: color.red, green: color.green, blue: color.blue,
            opacity: theme.backdrop.shownVeil))
      } else {
        backdrop.source = nil
        veil.background = nil
      }
      block.fontFamily = WinUI.FontFamily(desktopFontSource(theme.messageFontFamily ?? "Segoe UI"))
      let shown = blocks
      guard !shown.isEmpty else { return }
      replace(0..<shown.count, with: shown)
      updateHighlighters()
    }

    private func replace(_ range: Range<Int>, with replacement: [ConversationTextBlock]) {
      guard let inlines = block.inlines else { return }
      let start = inlineCounts[..<range.lowerBound].reduce(0, +)
      let removed = inlineCounts[range].reduce(0, +)
      for _ in 0..<removed { inlines.removeAt(UInt32(start)) }
      var index = start
      var counts: [Int] = []
      for written in replacement {
        let made = self.inlines(of: written)
        for inline in made {
          inlines.insertAt(UInt32(index), inline)
          index += 1
        }
        counts.append(made.count)
      }
      inlineCounts.replaceSubrange(range, with: counts)
      blocks.replaceSubrange(range, with: replacement)
    }

    private func inlines(of written: ConversationTextBlock) -> [WinUI.Inline] {
      var inlines: [WinUI.Inline] = []
      for paragraph in written.paragraphs {
        if let indent = Self.indent(paragraph.style.indent) {
          let run = WinUI.Run()
          run.text = indent
          inlines.append(run)
        }
        // The spans of one action are one link, for Tab as for Narrator: a fold's sign and title.
        var last: (action: ConversationTextAction, link: WinUI.Hyperlink, text: String)?
        for span in paragraph.spans where !span.text.isEmpty {
          let run = WinUI.Run()
          run.text = span.text
          style(run, span.style)
          guard let action = span.action else {
            inlines.append(run)
            last = nil
            continue
          }
          if let same = last, same.action == action {
            same.link.inlines.append(run)
            let text = same.text + span.text
            last = (action, same.link, text)
            Self.name(same.link, text, action)
            continue
          }
          let link = WinUI.Hyperlink()
          link.inlines.append(run)
          last = (action, link, span.text)
          Self.name(link, span.text, action)
          link.underlineStyle = span.style.isUnderlined ? .single : .none
          link.foreground = brush(theme.color(span.style.color))
          link.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated { self?.perform(action) }
          }
          inlines.append(link)
        }
        let lineBreak = WinUI.Run()
        lineBreak.text = "\n"
        inlines.append(lineBreak)
      }
      return inlines
    }

    /// A fold says whether it is open, in place of the sign drawn before its title.
    private static func name(
      _ link: WinUI.Hyperlink, _ text: String, _ action: ConversationTextAction
    ) {
      guard case .fold(let fold) = action, let sign = text.first, "▾▸".contains(sign) else {
        return
      }
      let title = text.dropFirst().trimmingCharacters(in: .whitespaces)
      guard !title.isEmpty else { return }
      WinUI.AutomationProperties.setName(link, SpokenState.expanded(title, !fold.expands))
    }

    /// Two em spaces a level.
    private static func indent(_ level: Int) -> String? {
      level > 0 ? String(repeating: "\u{2003}\u{2003}", count: level) : nil
    }

    private func style(_ run: WinUI.Run, _ style: ConversationSpanStyle) {
      run.foreground = brush(theme.color(style.color))
      if style.isBold { run.fontWeight = UWP.FontWeight(weight: 700) }
      if style.isItalic { run.fontStyle = .italic }
      if style.isMonospaced {
        run.fontFamily =
          theme.codeFontFamily.map { WinUI.FontFamily(desktopFontSource($0)) } ?? monospace
      }
      if style.isStrikethrough { run.textDecorations = .strikethrough }
      if style.scale != 1 { run.fontSize = Self.fontSize * style.scale }
    }

    // MARK: - Bands

    private struct Band: Hashable {
      var background: ConversationParagraphStyle.Background
      var text: ConversationTextRole
    }

    /// A highlighter per band and colour of text, over the characters of the paragraphs on it,
    /// counted as the text block counts them: UTF-16 code units, a line break each. A highlighter
    /// draws its text in its own colour, black unless told, and never in the run's.
    private func updateHighlighters() {
      var ranges: [Band: [WinUI.TextRange]] = [:]
      var position = 0
      for written in blocks {
        for paragraph in written.paragraphs {
          // The indent goes with the first span; neighbours of one colour make one range.
          var length = Self.indent(paragraph.style.indent)?.utf16.count ?? 0
          var role = paragraph.spans.first?.style.color ?? .text
          func close() {
            if let background = paragraph.style.background, length > 0 {
              ranges[Band(background: background, text: role), default: []].append(
                WinUI.TextRange(startIndex: Int32(position), length: Int32(length)))
            }
            position += length
            length = 0
          }
          for span in paragraph.spans {
            if span.style.color != role {
              close()
              role = span.style.color
            }
            length += span.text.utf16.count
          }
          close()
          position += 1
        }
      }
      guard let highlighters = block.textHighlighters else { return }
      highlighters.clear()
      // In high contrast Windows gives a highlighted text its own colour, which could not be read on
      // the band's: there is no band then.
      guard !DesktopDisplay.shared.increasedContrast else { return }
      for (band, list) in ranges {
        let highlighter = WinUI.TextHighlighter()
        highlighter.background = brush(theme.color(band.background))
        highlighter.foreground = brush(theme.color(band.text))
        guard let target = highlighter.ranges else { continue }
        for range in list { target.append(range) }
        highlighters.append(highlighter)
      }
    }

    // MARK: - Colours

    private func brush(_ color: ThemeColor) -> WinUI.SolidColorBrush {
      let key = color.hex + String(color.opacity)
      if let brush = brushes[key] { return brush }
      func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
      let brush = WinUI.SolidColorBrush(
        UWP.Color(
          a: byte(color.opacity), r: byte(color.red), g: byte(color.green), b: byte(color.blue)))
      brushes[key] = brush
      return brush
    }

    // MARK: - Scrolling

    private var isAtEnd: Bool {
      scrollViewer.verticalOffset >= scrollViewer.scrollableHeight - 8
    }

    private func viewChanged() {
      guard !isLoadingEarlier, scrollViewer.verticalOffset <= 1,
        scrollViewer.scrollableHeight > 0, blocks.first?.id == "earlier"
      else { return }
      isLoadingEarlier = true
      reachedTop()
    }
  }
#endif
