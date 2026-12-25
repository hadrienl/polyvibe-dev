import Foundation
import VibeAgentTools

// The servers of tools a bridge can stand for, the web view's among them (#492): the definition
// itself is in VibeAgentTools, without the web view.
extension AgentToolServerDefinition {
  /// Every server the bridge can stand for.
  public static let all: [AgentToolServerDefinition] = [.browser, .coordination, .voice]

  /// The server a bridge names; a bridge that names none is the web view's, as every bridge was
  /// before #352 — an agent left running in the terminal host since then still says nothing.
  public static func named(_ name: String?) -> AgentToolServerDefinition? {
    guard let name else { return .browser }
    return all.first { $0.name == name }
  }

  /// The web view's tools (#69).
  public static let browser = AgentToolServerDefinition(
    name: BrowserToolCatalog.serverName,
    instructions: """
      These tools drive the web view of this Polyvibe session, beside its terminal: open \
      a preview, reload it, read it, look at its console, click and type in it. The user sees \
      every tab and every action. Whenever the user should see a page — a preview, a document \
      or an artifact you made, a pull request, a ticket — open it with tab_open rather than in a \
      browser: it appears beside this terminal.
      """,
    tools: BrowserToolCatalog.tools.map {
      Tool(name: $0.name, description: $0.description, inputSchema: $0.inputSchema)
    },
    closedMessage: BrowserBridge.closedMessage,
    refusal:
      "This process cannot drive a session's web view: it does not run in the terminal of a "
      + "Polyvibe session, or agents are not given the web view (Settings › Web View).")
}
