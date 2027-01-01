import AppKit
import os

/// Says in the system log when a composer's field and its draft part ways (#965): the text shown,
/// the placeholder still under it, Send dimmed. Never what the text says — only lengths, and what
/// happened to the field just before.
///
///     /usr/bin/log show --last 1d --predicate 'category == "composer-field"'
@MainActor
final class ComposerFieldTrace {
  enum Gap: String {
    /// The field's edits no longer reach the draft.
    case draftMissed
    /// The draft has the text; the view was not evaluated again with it.
    case viewStale
  }

  nonisolated private static let log = Logger(
    subsystem: "eu.hadrien.VibeManager", category: "composer-field")
  /// What happened to the fields of every conversation: one may be the cause of another's trouble.
  private(set) static var events: [(date: Date, text: String)] = []

  static func note(_ text: String) {
    // The steps of a download say the same again and again.
    guard events.last?.text != text else { return }
    events.append((Date(), text))
    if events.count > 40 { events.removeFirst(events.count - 40) }
  }

  /// The draft the view was last evaluated with, and the draft as it is now.
  var rendered = ""
  var draft: (() -> String)?
  /// What the field is like now, for the report.
  var state: () -> String = { "" }
  var report: (String) -> Void = { text in
    ComposerFieldTrace.log.error("\(text, privacy: .public)")
  }
  let delay: Duration
  private(set) var gap: Gap?
  private weak var textView: NSTextView?
  private var check: Task<Void, Never>?

  init(delay: Duration = .milliseconds(700)) {
    self.delay = delay
  }

  static func gap(shown: String, draft: String, rendered: String) -> Gap? {
    if shown != draft { return .draftMissed }
    return rendered != draft ? .viewStale : nil
  }

  /// Follows the edits of `textView` by their notification, which needs no delegate.
  func follow(_ textView: NSTextView) {
    guard self.textView !== textView else { return }
    stop()
    self.textView = textView
    NotificationCenter.default.addObserver(
      self, selector: #selector(edited), name: NSText.didChangeNotification, object: textView)
  }

  func stop() {
    NotificationCenter.default.removeObserver(self)
    check?.cancel()
    check = nil
    textView = nil
  }

  @objc private func edited(_ notification: Notification) {
    guard check == nil else { return }
    check = Task { [weak self, delay] in
      // Looked at again while they differ: what puts them right tells as much as what broke them.
      repeat {
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled else { return }
      } while self?.compare() == true
      self?.check = nil
    }
  }

  /// Whether they still differ.
  private func compare() -> Bool {
    guard let textView, let draft = draft?() else { return false }
    // An input method composing writes nothing in the draft yet.
    guard !textView.hasMarkedText() else { return gap != nil }
    let shown = textView.string
    let found = Self.gap(shown: shown, draft: draft, rendered: rendered)
    if found != gap {
      let lengths =
        "shown=\(shown.utf16.count) draft=\(draft.utf16.count) rendered=\(rendered.utf16.count)"
      let now = Date()
      let recent = Self.events.map {
        String(format: "-%.1fs ", now.timeIntervalSince($0.date)) + $0.text
      }
      report(
        "\(found?.rawValue ?? "recovered") \(lengths) \(state()) | \(recent.joined(separator: "; "))"
      )
      gap = found
    }
    return found != nil
  }
}
