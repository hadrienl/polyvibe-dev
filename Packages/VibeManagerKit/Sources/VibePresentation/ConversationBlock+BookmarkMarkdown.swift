import Foundation
import VibeApplication

extension ConversationBlock {
  /// The Markdown a bookmark of the block is set in: its text, its reasoning, or its plan.
  package var bookmarkMarkdown: String? {
    guard case .entry(let entry) = self else { return nil }
    switch entry.content {
    case .userPrompt(let text, _), .agentText(let text): return text
    case .reasoning(let text): return text
    case .tool(let call) where call.kind == .plan: return call.parameter(.plan)
    default: return nil
    }
  }
}
