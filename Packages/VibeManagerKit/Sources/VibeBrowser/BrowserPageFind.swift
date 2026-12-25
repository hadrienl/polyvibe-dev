import Foundation
import Observation
import WebKit

/// The search of one tab's page (#806): the text looked for, whether its bar is open, and whether
/// the last search came back empty. WebKit finds, selects and scrolls to the match.
@MainActor
@Observable
public final class BrowserPageFind {
  public private(set) var isShown = false
  public private(set) var text = ""
  /// The last search found nothing.
  public private(set) var isNotFound = false

  @ObservationIgnored private let webView: @MainActor () -> WKWebView?
  /// The latest search: the answer of an earlier one, still on its way, is dropped.
  @ObservationIgnored private var latest = 0

  init(webView: @escaping @MainActor () -> WKWebView?) {
    self.webView = webView
  }

  public func show() {
    isShown = true
  }

  /// Closes the bar. The match stays selected in the page, and the text is kept for ⌘G and for the
  /// next ⌘F.
  public func close() {
    isShown = false
    isNotFound = false
  }

  /// The text changed in the field: its first match from the one selected so far, which typing one
  /// more letter, or removing one, does not skip.
  public func search(_ text: String) {
    guard text != self.text else { return }
    // At once, not with the answer: the field shows it.
    self.text = text
    Task { await find(backwards: false, fromSelectionStart: true) }
  }

  public func next() async {
    await find(backwards: false, fromSelectionStart: false)
  }

  public func previous() async {
    await find(backwards: true, fromSelectionStart: false)
  }

  /// Another document: what was not found in the previous one says nothing of it.
  func pageDidChange() {
    latest += 1
    isNotFound = false
  }

  private func find(backwards: Bool, fromSelectionStart: Bool) async {
    latest += 1
    let search = latest
    let text = text
    guard let webView = webView() else { return }
    if fromSelectionStart {
      let move = text.isEmpty ? "removeAllRanges" : "collapseToStart"
      _ = try? await webView.evaluateJavaScript(
        "(() => { const s = getSelection(); if (s && s.rangeCount) s.\(move)(); return true; })()",
        in: nil, contentWorld: .defaultClient)
      guard search == latest else { return }
    }
    guard !text.isEmpty else {
      isNotFound = false
      return
    }
    let configuration = WKFindConfiguration()
    configuration.backwards = backwards
    configuration.caseSensitive = false
    configuration.wraps = true
    let result = try? await webView.find(text, configuration: configuration)
    guard search == latest, let result else { return }
    isNotFound = !result.matchFound
  }
}
