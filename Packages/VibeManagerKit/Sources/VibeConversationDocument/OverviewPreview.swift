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

  /// The start of a message on one line, by the Mac's rules (`bookmarkExcerpt`): the sessions
  /// Polyvibe's news is about, a reply's own words without what it quotes, a text without its
  /// Markdown; what the tools did, as the page writes it.
  @MainActor
  static func excerpt(of block: ConversationBlock) -> String {
    if let relayed = ConversationModel.relayedMessage(of: block) {
      if case .application = relayed.sender, !relayed.children.isEmpty {
        return oneLine(relayed.children.joined(separator: ", "))
      }
      return oneLine(plain(relayed.body))
    }
    if case .entry(let entry) = block {
      switch entry.content {
      case .userPrompt(let prompt, let attachments):
        let shown = ReplyLinks.shown(prompt, attachments: attachments).message
        return oneLine(CoordinatorInstructions.userText(of: shown) ?? shown)
      case .agentText(let text), .reasoning(let text?): return oneLine(plain(text))
      default: break
      }
    }
    let builder = ConversationTextBuilder(
      isExpanded: { _ in false }, isToggled: { _, _ in false }, isSubagentExpanded: { _ in false },
      markdown: { MarkdownDocument.blocks(from: String($0.prefix(2_000))) })
    let words = builder.paragraphs(block, indent: 0).lazy.filter { paragraph in
      switch paragraph.kind {
      case .author, .attachment, .control: false
      default: true
      }
    }
    .map { $0.text.split(whereSeparator: \.isNewline).joined(separator: " ") }
    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    return oneLine(words.prefix(6).joined(separator: " "))
  }

  /// Only the start is shown: only the start is read.
  private static func plain(_ markdown: String) -> String {
    MarkdownDocument.plainText(from: String(markdown.prefix(2_000)))
  }

  private static func oneLine(_ text: String) -> String {
    let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
      .trimmingCharacters(in: .whitespaces)
    return line.count > 120 ? String(line.prefix(119)) + "…" : line
  }
}
