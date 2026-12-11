import Foundation

/// Where the main window was, and how large, when it was last left (#493): what Windows and Linux
/// restore at launch, as the Mac's window restores its own frame.
///
/// Windows gives the window's normal place — not maximized — in pixels of the work area, which
/// `SetWindowPlacement` takes back as it is. GTK 4 lets an application set only its window's size,
/// in logical pixels: on Linux there is no position.
public struct WindowFrame: Codable, Equatable, Sendable {
  public var x: Int?
  public var y: Int?
  public var width: Int
  public var height: Int
  public var isMaximized: Bool

  public init(x: Int? = nil, y: Int? = nil, width: Int, height: Int, isMaximized: Bool = false) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.isMaximized = isMaximized
  }

  /// The largest coordinate either system takes.
  static let largest = 32_767
  /// Below this, a size is not one a person left the window at: a file edited by hand.
  static let smallest = 200

  /// The frame as a window can take it, or `nil` when its size is not one: a position outside
  /// any coordinate is dropped, the size kept.
  public var restorable: WindowFrame? {
    let sizes = Self.smallest...Self.largest
    guard sizes.contains(width), sizes.contains(height) else { return nil }
    var frame = self
    let positions = -Self.largest...Self.largest
    if let x, let y, positions.contains(x), positions.contains(y) {
      return frame
    }
    frame.x = nil
    frame.y = nil
    return frame
  }
}

/// `window.json`, in the data folder: replaced whole at each write, and forgotten when it cannot
/// be read — the window then opens at its default size.
public struct FileWindowFrameStore: Sendable {
  public let url: URL

  public init(directory: URL) {
    url = directory.appendingPathComponent("window.json", isDirectory: false)
  }

  public func read() -> WindowFrame? {
    JSONDocument<WindowFrame>(url: url).read()?.restorable
  }

  public func write(_ frame: WindowFrame) {
    JSONDocument<WindowFrame>(url: url).write(frame)
  }
}
