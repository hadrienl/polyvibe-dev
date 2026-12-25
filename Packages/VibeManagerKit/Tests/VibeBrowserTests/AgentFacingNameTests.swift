import Testing
import VibeApplication

@testable import VibeBrowser

/// Every word the application says to an agent names it Polyvibe (#752): the rename (ADR 0046)
/// missed the texts where the former name was cut over two source lines.
struct AgentFacingNameTests {
  private static let servers: [AgentToolServerDefinition] = [.browser, .coordination, .voice]

  private static var texts: [(String, String)] {
    var texts: [(String, String)] = [
      ("coordinator instructions", CoordinatorInstructions.text),
      ("coordinator compaction focus", CoordinatorInstructions.compactFocus),
      ("coordination turned on", CoordinatorInstructions.turnedOn),
      ("coordination turned off", CoordinatorInstructions.turnedOff),
    ]
    for server in servers {
      texts.append(("\(server.name) instructions", server.instructions))
      texts.append(("\(server.name) closed message", server.closedMessage))
      texts.append(("\(server.name) refusal", server.refusal))
      for tool in server.tools {
        texts.append(("\(server.name) \(tool.name)", tool.description))
      }
    }
    for tool in BrowserToolCatalog.tools {
      texts.append(("browser catalog \(tool.name)", tool.description))
    }
    return texts
  }

  @Test func noTextSaidToAnAgentNamesTheFormerApplication() {
    for (label, text) in Self.texts {
      let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      #expect(!flat.localizedCaseInsensitiveContains("Vibe Manager"), "\(label): \(flat)")
    }
  }
}
