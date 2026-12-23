#if os(Windows)
  import Foundation
  import SwiftCrossUI
  import UWP
  import VibeDomain
  import VibeDesktopComposition
  import VibePresentation
  import WinUI
  import WinUIBackend

  /// What Open Quickly found, on Windows: ten rows made once, whose words are changed at each
  /// letter. Laid out by SwiftCrossUI, they took more than 100 ms a letter on Linux (#497).
  @MainActor
  final class QuickOpenList {
    @MainActor private final class Row {
      let button = WinUI.Button()
      let name = WinUI.TextBlock()
      let detail = QuickOpenList.caption()
      var line: QuickOpenForm.Row?
    }

    let element = WinUI.ScrollViewer()
    private(set) var shown: QuickOpenForm?
    private let position = QuickOpenList.caption()
    private let header = QuickOpenList.caption()
    private let rows: [Row]
    private let notice = WinUI.TextBlock()
    private let indexing = QuickOpenList.caption()
    private let help = QuickOpenList.caption()

    init(choose: @escaping @MainActor (SessionID) -> Void) {
      var rows: [Row] = []
      for _ in 0..<QuickOpenForm.visibleRows { rows.append(Row()) }
      self.rows = rows
      let column = WinUI.StackPanel()
      column.spacing = 4
      column.children.append(position)
      column.children.append(header)
      for row in rows {
        row.name.textTrimming = .characterEllipsis
        let texts = WinUI.StackPanel()
        texts.spacing = 2
        texts.children.append(row.name)
        texts.children.append(row.detail)
        row.button.content = texts
        row.button.horizontalAlignment = .stretch
        row.button.horizontalContentAlignment = .left
        row.button.borderThickness = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
        row.button.click.addHandler { [weak row] _, _ in
          MainActor.assumeIsolated {
            if let line = row?.line { choose(line.sessionID) }
          }
        }
        column.children.append(row.button)
      }
      for label in [notice, indexing, help] {
        label.textWrapping = .wrap
        column.children.append(label)
      }
      element.content = column
    }

    func show(_ form: QuickOpenForm) {
      guard form != shown else { return }
      shown = form
      Self.set(position, to: form.position)
      Self.set(header, to: form.header)
      for (index, row) in rows.enumerated() {
        show(index < form.rows.count ? form.rows[index] : nil, in: row)
      }
      Self.set(notice, to: form.notice)
      Self.set(indexing, to: form.indexing)
      Self.set(help, to: form.help)
    }

    private func show(_ line: QuickOpenForm.Row?, in row: Row) {
      guard let line else {
        row.line = nil
        row.button.visibility = .collapsed
        return
      }
      guard line != row.line else { return }
      row.line = line
      row.button.visibility = .visible
      row.name.text = line.title
      row.detail.text = line.detail
      row.button.background = WinUI.SolidColorBrush(
        UWP.Color(a: line.isSelected ? 56 : 0, r: 0, g: 120, b: 215))
      NativeAccessibility.setLabel(line.accessibilityLabel, of: row.button)
    }

    /// For the interface proof: a frame, even when the letter typed changed no row. XAML tells of
    /// one only when something is to be drawn: an opacity nobody can tell from the other.
    func requestFrame() { element.opacity = element.opacity == 1 ? 0.999 : 1 }

    /// Whether `observeFrameStarts` tells anything.
    static let tellsFrameStarts = true

    /// For the interface proof: calls `handler` as each frame starts, before it is laid out.
    static func observeFrameStarts(_ handler: @escaping @MainActor () -> Void) {
      WinUI.CompositionTarget.rendering.addHandler { _, _ in
        MainActor.assumeIsolated { handler() }
      }
    }

    private static func set(_ label: WinUI.TextBlock, to text: String?) {
      label.visibility = text == nil ? .collapsed : .visible
      if let text { label.text = text }
      label.opacity = captionOpacity
    }

    private static var captionOpacity: Double {
      DesktopDisplay.shared.increasedContrast ? 1 : 0.7
    }

    private static func caption() -> WinUI.TextBlock {
      let label = WinUI.TextBlock()
      label.fontSize = 12
      label.opacity = captionOpacity
      label.textTrimming = .characterEllipsis
      return label
    }
  }

  /// The list, as large as the stage leaves it: a letter typed changes nothing here.
  struct QuickOpenListView: WinUIElementRepresentable {
    let screen: CreationScreen

    func makeWinUIElement(context _: Context) -> WinUI.ScrollViewer {
      screen.makeQuickOpenList().element
    }

    func updateWinUIElement(_: WinUI.ScrollViewer, context _: Context) {
      // Its words are given by the screen, not by SwiftCrossUI.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.ScrollViewer, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, proposal.height ?? 400)
    }
  }
#endif
