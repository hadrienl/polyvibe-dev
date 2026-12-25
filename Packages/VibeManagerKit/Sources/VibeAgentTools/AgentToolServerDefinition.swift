import Foundation

/// One of the application's tool servers, as an agent sees it: its name, what it says of itself, and
/// its tools (#69, #352).
///
/// Every server shares the one channel and the one bridge: the bridge names its server when it says
/// hello, and the application answers with that server's tools, for the sessions that server lets in.
/// Known to the bridge as well, which lists a server's tools by itself while the application is
/// closed.
public struct AgentToolServerDefinition: Sendable {
  public struct Tool: Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
      self.name = name
      self.description = description
      self.inputSchema = inputSchema
    }
  }

  /// The name the agent knows the server by, and prefixes its tools with.
  public let name: String
  /// Given to the agent at `initialize`.
  public let instructions: String
  public let tools: [Tool]
  /// Tools the server no longer lists and still answers: an agent started before one moved to
  /// another server keeps the list it was given.
  public let formerTools: Set<String>
  /// What a call answers while the application is closed.
  public let closedMessage: String
  /// What a process the server does not let in is told.
  public let refusal: String

  public init(
    name: String, instructions: String, tools: [Tool], formerTools: Set<String> = [],
    closedMessage: String, refusal: String
  ) {
    self.formerTools = formerTools
    self.name = name
    self.instructions = instructions
    self.tools = tools
    self.closedMessage = closedMessage
    self.refusal = refusal
  }

  public func knows(tool name: String) -> Bool {
    formerTools.contains(name) || tools.contains { $0.name == name }
  }

  /// `tools/list`'s answer.
  public var listResult: JSONValue {
    [
      "tools": .array(
        tools.map { tool in
          [
            "name": .string(tool.name),
            "description": .string(tool.description),
            "inputSchema": tool.inputSchema,
          ]
        })
    ]
  }
}
