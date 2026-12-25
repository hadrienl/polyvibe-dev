import Foundation

#if canImport(AppKit)
  import AppKit
#endif

/// How an address that `LinkRouting` lets out of the application is handed to macOS (#245).
///
/// A page is opened **with the default browser, named explicitly**, never left to the application
/// macOS picks for the file: « Open in Browser » keeps its word, and a page file that is something
/// else in disguise is shown as text by a browser rather than run. A mail address goes to the mail
/// application. Anything else is not opened.
public enum ExternalOpening: Equatable, Sendable {
  /// A page, in the default browser.
  case inBrowser(URL)
  /// A `mailto:` address, with the application macOS has for it.
  case withMailApplication(URL)

  /// What `open` would do with `url`; `nil` when it opens nothing.
  public static func plan(for url: URL) -> ExternalOpening? {
    switch LinkRouting.externalRoute(for: url) {
    case .browser: .inBrowser(url)
    case .system: .withMailApplication(url)
    case .webView, .newTab, .session, .refused: nil
    }
  }

  #if canImport(AppKit)
    /// Opens `url` as `plan(for:)` says. Returns whether anything was handed to macOS.
    @MainActor
    @discardableResult
    public static func open(_ url: URL) -> Bool {
      switch plan(for: url) {
      case .inBrowser(let page):
        guard let probe = URL(string: "https://example.com"),
          let browser = NSWorkspace.shared.urlForApplication(toOpen: probe)
        else { return false }
        // Opens outside: a page (`LinkRouting.isPage`), in the default browser named explicitly.
        NSWorkspace.shared.open(
          [page], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
        return true
      case .withMailApplication(let address):
        // Opens outside: a mail address (`LinkRouting.isMail`), which only drafts a message.
        return NSWorkspace.shared.open(address)
      case nil:
        return false
      }
    }
  #else
    /// Who hands an address to Windows or Linux (#484): `ShellExecuteW` on Windows, `xdg-open`
    /// on Linux, installed by the application as it starts. Until one is, nothing is opened.
    @MainActor public static var opener: (any ExternalOpener)?

    /// Opens `url` as `plan(for:)` says, through `opener`. Returns whether anything was handed to
    /// the system.
    @MainActor
    @discardableResult
    public static func open(_ url: URL) -> Bool {
      guard let opening = plan(for: url), let opener else { return false }
      // Opens outside: what `plan(for:)` allowed — a page or a mail address, nothing else.
      return opener.open(opening)
    }
  #endif
}

#if !canImport(AppKit)
  /// The port through which an address leaves the application on Windows and Linux (#484): what
  /// `NSWorkspace` does on the Mac. It is handed an opening `ExternalOpening.plan(for:)` already
  /// allowed, and only ever opens that one address, as one argument, never through a shell.
  ///
  /// As on the Mac, `.inBrowser` names the default browser explicitly rather than the program the
  /// system has for the file's type, so that a page file that is something else in disguise is
  /// shown as text by a browser rather than run; `.withMailApplication` goes to the mail program.
  public protocol ExternalOpener: Sendable {
    /// Hands `opening` to the system. Answers whether it was handed.
    @MainActor func open(_ opening: ExternalOpening) -> Bool
  }
#endif
