import Foundation
import VibeDomain

/// What a tool gives back: text, and images.
public struct BrowserToolResult: Hashable, Sendable {
  public enum Content: Hashable, Sendable {
    case text(String)
    case image(Data, mimeType: String)
  }

  public var content: [Content]
  public var isError: Bool

  public init(content: [Content], isError: Bool = false) {
    self.content = content
    self.isError = isError
  }

  public static func text(_ text: String) -> Self {
    Self(content: [.text(text)])
  }

  public static func error(_ text: String) -> Self {
    Self(content: [.text(text)], isError: true)
  }

  package var json: JSONValue {
    [
      "content": .array(
        content.map { item in
          switch item {
          case .text(let text):
            return ["type": "text", "text": .string(text)]
          case .image(let data, let mimeType):
            return [
              "type": "image", "data": .string(data.base64EncodedString()),
              "mimeType": .string(mimeType),
            ]
          }
        }),
      "isError": .bool(isError),
    ]
  }
}

/// Runs one tool for one session: the web view's tools, or another server's (#352).
@MainActor
public protocol BrowserToolRunning: AnyObject {
  func run(tool: String, arguments: JSONValue, session: SessionID) async -> BrowserToolResult
}
