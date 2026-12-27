import Foundation
import VibeApplication
import VibeMarkdown
import VibePresentation

/// The moments under the pointer, level with their icon (#903).
public struct OverviewPreview: Equatable, Sendable {
  /// Who wrote a message.
  public enum Author: Equatable, Sendable {
    case user
    case agent(String)
    case application
    case coordinator(String)
  }

  public struct Item: Equatable, Sendable {
    public var moment: ConversationMoment
    /// Of a message bookmarked, or the user's: who wrote it, and its start.
    public var author: Author?
    public var excerpt = ""
  }

  /// Where the icon is, from the top of the drawing.
  public var y: Double
  public var items: [Item]
  /// Those of the icon left out.
  public var more: Int

  /// As the Mac's preview: an icon may stand for hundreds.
  public static let limit = 8
}

extension OverviewPreview.Item {
  @MainActor
  init(moment: ConversationMoment, block: ConversationBlock?, agentName: String) {
    self.moment = moment
    guard moment.kind == .bookmark || moment.kind == .message, let block else { return }
    excerpt = Self.excerpt(of: block)
    guard case .entry(let entry) = block else { return }
    switch entry.content {
    case .userPrompt:
      switch ConversationModel.relayedMessage(of: block)?.sender {
      case .application: author = .application
      case .coordinator(let name): author = .coordinator(name)
      case nil: author = .user
      }
    case .agentText: author = .agent(agentName)
    default: break
    }
  }

  /// The start of a message as the page writes it, without its Markdown, on one line.
  static func excerpt(of block: ConversationBlock) -> String {
    let builder = ConversationTextBuilder(
      isExpanded: { _ in false }, isToggled: { _, _ in false }, isSubagentExpanded: { _ in false },
      // Only the start is shown: only the start is read.
      markdown: { MarkdownDocument.blocks(from: String($0.prefix(2_000))) })
    let words = builder.paragraphs(block, indent: 0).lazy.filter { paragraph in
      switch paragraph.kind {
      case .author, .attachment, .control: false
      default: true
      }
    }
    .map { $0.text.split(whereSeparator: \.isNewline).joined(separator: " ") }
    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    let line = words.prefix(6).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    return line.count > 120 ? String(line.prefix(119)) + "…" : line
  }
}
