import AppKit
import os

/// A composer's field found apart from its draft (#965): which way, and the field's state and
/// recent events. Made of names and lengths only, never of what was typed.
public struct ComposerFieldGap: Sendable {
  public let kind: String
  public let details: String

  init(kind: String, details: String) {
    self.kind = kind
    self.details = details
  }
}

/// Says in the system log when a composer's field and its draft part ways (#965): the text shown,
/// the placeholder still under it, Send dimmed. Never what the text says — only lengths, and what
/// happened to the field just before.
///
///     /usr/bin/log show --last 1d --predicate 'category == "composer-field"'
///
/// An incident also goes to `report`, once: when it is over, or after a while if it lasts.
@MainActor
final class ComposerFieldTrace {
  enum Gap: String {
    /// The field's edits no longer reach the draft.
    case draftMissed
    /// The draft has the text; the view was not evaluated again with it.
    case viewStale
  }

  nonisolated private static let logger = Logger(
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
  var report: ((ComposerFieldGap) -> Void)?
  var log: (String) -> Void = { text in
    ComposerFieldTrace.logger.error("\(text, privacy: .public)")
  }
  let delay: Duration
  private(set) var gap: Gap?
  /// The looks it takes to believe a gap: under load, the view may be one late.
  static let confirmingLooks = 3
  /// A gap that lasts is reported without waiting for its end, which may be the application's.
  static let sendingLooks = 20
  private var looks = 0
  private var began = Date()
  private var lines: [String] = []
  private var isSent = false
  private(set) weak var textView: NSTextView?
  /// Whether a text view not followed is this composer's all the same.
  var isMine: ((NSTextView) -> Bool)?
  private var check: Task<Void, Never>?

  init(delay: Duration = .milliseconds(700)) {
    self.delay = delay
    NotificationCenter.default.addObserver(
      self, selector: #selector(edited), name: NSText.didChangeNotification, object: nil)
  }

  static func gap(shown: String, draft: String, rendered: String) -> Gap? {
    if shown != draft { return .draftMissed }
    return rendered != draft ? .viewStale : nil
  }

  func follow(_ textView: NSTextView) {
    guard self.textView !== textView else { return }
    stop()
    self.textView = textView
  }

  func stop() {
    check?.cancel()
    check = nil
    finish("the field is gone")
    textView = nil
  }

  /// Every text view's edits are heard, by a notification that needs no delegate: a field its
  /// composer lost track of is one of the faults looked for.
  @objc private func edited(_ notification: Notification) {
    guard let edited = notification.object as? NSTextView else { return }
    if edited !== textView {
      guard isMine?(edited) == true else { return }
      Self.note("a field its composer did not know")
      follow(edited)
    }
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
    guard let found = Self.gap(shown: shown, draft: draft, rendered: rendered) else {
      finish("recovered")
      return false
    }
    looks += 1
    if gap != found {
      gap = found
      let lengths =
        "shown=\(shown.utf16.count) draft=\(draft.utf16.count) rendered=\(rendered.utf16.count)"
      lines.append("\(found.rawValue) \(lengths) \(state())")
    }
    if looks == Self.confirmingLooks {
      began = Date()
      lines.append("before: " + Self.recentEvents())
      log(lines.joined(separator: " | "))
    }
    if looks == Self.sendingLooks { send("still there") }
    return true
  }

  /// The incident is over: one seen once only was the view catching up, and is nobody's business.
  private func finish(_ outcome: String) {
    if looks >= Self.confirmingLooks {
      log(outcome)
      send(outcome)
    }
    gap = nil
    looks = 0
    lines = []
    isSent = false
  }

  private func send(_ outcome: String) {
    guard !isSent else { return }
    isSent = true
    let kind = lines.first?.prefix { $0 != " " } ?? ""
    let after = String(format: "%.1f", Date().timeIntervalSince(began))
    report?(
      ComposerFieldGap(
        kind: String(kind),
        details: (lines + ["\(outcome) after \(after) s", "since: " + Self.recentEvents()])
          .joined(separator: "\n")))
  }

  private static func recentEvents() -> String {
    let now = Date()
    return events.map { String(format: "-%.1fs ", now.timeIntervalSince($0.date)) + $0.text }
      .joined(separator: "; ")
  }
}
