import Foundation
import VibeDomain

/// The voice's tool (#771, #777), and the name agents know its server by: a server of its own,
/// given to every session — a coordinator's child included, which has no coordination tools.
public enum VoiceToolCatalog {
  public static let serverName = "vibe-voice"

  /// The most `speak` reads: a call for attention, not an answer read aloud.
  public static let speakLimit = 300

  public static let tools: [AgentToolServerDefinition.Tool] = [
    .init(
      name: "speak",
      description: """
        Says a short text aloud to the user, with the voice they chose in Polyvibe: to be heard \
        when they may not be looking, before you need them. One or two plain sentences, \
        \(speakLimit) characters at most, in the language the answer names: the voice reads one \
        language, the user's choice. It answers once the text has been heard to its end, a few \
        seconds later, or up to a minute when the voice has to load first; a text said while \
        another is said waits for it. Refused without the voice model, which the user installs \
        in Settings, and while the user dictates.
        """,
      inputSchema: [
        "type": "object",
        "properties": ["text": ["type": "string"]],
        "required": ["text"],
        "additionalProperties": false,
      ])
  ]
}

extension AgentToolServerDefinition {
  /// The voice (#777), given to every session.
  public static let voice = AgentToolServerDefinition(
    name: VoiceToolCatalog.serverName,
    instructions: """
      This tool makes Polyvibe say a short text aloud to the user, with the voice they chose: \
      use it to be heard before you need them, when they may not be looking at your session.
      """,
    tools: VoiceToolCatalog.tools,
    closedMessage:
      "Polyvibe is not open: its voice only speaks while the application is. Tell the user in "
      + "writing.",
    refusal:
      "This process cannot use Polyvibe's voice: it does not run in the terminal of a Polyvibe "
      + "session.")
}
