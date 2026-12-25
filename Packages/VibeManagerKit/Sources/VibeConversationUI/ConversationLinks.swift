import AppKit
import SwiftUI
import VibeApplication

/// How a conversation opens its links: the session's rule, set by the workspace (#186). Unset — a
/// preview, a test — links go where SwiftUI's `openURL` sends them.
public struct ConversationLinks: Sendable {
  public var workingDirectory: URL?
  public var open: @MainActor @Sendable (URL, LinkGesture) -> Void
  /// Whether the session has a web view, for the menu of a link.
  public var hasWebView: @MainActor @Sendable () -> Bool

  public init(
    workingDirectory: URL? = nil,
    open: @escaping @MainActor @Sendable (URL, LinkGesture) -> Void,
    hasWebView: @escaping @MainActor @Sendable () -> Bool
  ) {
    self.workingDirectory = workingDirectory
    // Opens outside: stores the session link router; no URL is opened here.
    self.open = open
    self.hasWebView = hasWebView
  }

  /// A click, which follows Settings, and ⌥ read from the click itself.
  @MainActor
  public func click(_ url: URL) {
    if MarkdownDocument.localLink(url.absoluteString) != nil {
      switch localFile(for: url).flatMap(LocalReveal.init) {
      case .file(let file): NSWorkspace.shared.activateFileViewerSelecting([file])
      // In Finder by name: opening the folder would launch it, were it an application.
      case .folder(let folder):
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
      case nil: NSSound.beep()
      }
      return
    }
    let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
    // Opens outside: web and mail URLs use the session link router; local targets returned above.
    open(url, .click(alternate: flags.contains(.option)))
  }

  func localFile(for url: URL) -> URL? {
    guard let local = MarkdownDocument.localLink(url.absoluteString) else { return nil }
    let path = local.path.replacingOccurrences(
      of: #":\d+(?:[:-]\d+)?$"#, with: "", options: .regularExpression)
    if path.hasPrefix("~/") {
      return URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL
    }
    if path.hasPrefix("/") {
      return URL(fileURLWithPath: path).standardizedFileURL
    }
    return workingDirectory?.appendingPathComponent(path).standardizedFileURL
  }

  @MainActor
  func perform(_ action: LinkMenuAction, on url: URL) {
    if let gesture = action.gesture {
      // Opens outside: uses the session link router, which rejects executable URL schemes.
      open(url, gesture)
    } else {
      LinkPasteboard.copy(url)
    }
  }

  @MainActor
  func actions(for url: URL) -> [LinkMenuAction] {
    if MarkdownDocument.localLink(url.absoluteString) != nil { return [.copy] }
    return LinkMenuAction.actions(for: url, hasWebView: hasWebView())
  }
}

/// What Finder shows for a local link.
enum LocalReveal: Equatable {
  case file(URL)
  /// The file is gone — a temporary one, often —, its folder is still there.
  case folder(URL)

  init?(_ file: URL) {
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    let folder = file.deletingLastPathComponent()
    if manager.fileExists(atPath: file.path) {
      self = .file(file)
    } else if manager.fileExists(atPath: folder.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    {
      self = .folder(folder)
    } else {
      return nil
    }
  }
}

private struct ConversationLinksKey: EnvironmentKey {
  static let defaultValue: ConversationLinks? = nil
}

extension EnvironmentValues {
  public var conversationLinks: ConversationLinks? {
    get { self[ConversationLinksKey.self] }
    set { self[ConversationLinksKey.self] = newValue }
  }
}

enum LinkPasteboard {
  @MainActor
  static func copy(_ url: URL) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text(of: url), forType: .string)
  }

  /// A local path is copied as it is written, not percent-encoded.
  static func text(of url: URL) -> String {
    MarkdownDocument.localLink(url.absoluteString)?.path ?? url.absoluteString
  }
}

/// The menu items of a link, for a text view's menu. Without the session's rule, only Copy Link.
@MainActor
enum LinkMenuItems {
  static func items(for url: URL, links: ConversationLinks?) -> [NSMenuItem] {
    let actions = links?.actions(for: url) ?? [.copy]
    return actions.map { action in
      ClosureMenuItem(title: action.title) {
        if let links {
          links.perform(action, on: url)
        } else {
          LinkPasteboard.copy(url)
        }
      }
    }
  }

}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
  private let perform: () -> Void

  init(title: String, perform: @escaping () -> Void) {
    self.perform = perform
    super.init(title: title, action: #selector(run), keyEquivalent: "")
    target = self
  }

  required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

  @objc private func run() {
    perform()
  }
}

/// The actions of a link, for a SwiftUI menu.
struct LinkMenuButtons: View {
  let url: URL
  @Environment(\.conversationLinks) private var links

  var body: some View {
    ForEach(links?.actions(for: url) ?? [.copy], id: \.title) { action in
      Button(action.title) {
        if let links {
          links.perform(action, on: url)
        } else {
          LinkPasteboard.copy(url)
        }
      }
    }
  }
}
