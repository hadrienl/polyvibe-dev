import VibeApplication
import VibeDomain

/// How a session's agent and its model are named, wherever they are (#575): the agent's name,
/// and the model's as its catalogue gives it — "Claude Code · Opus 5.5" — or its identifier when
/// the catalogue does not list it. The one source of that label: `AppModel.agentLabels`.
package struct AgentLabels: Equatable {
  let names: [String: String]
  /// Provider, then model identifier, to the model's name.
  var models: [String: [String: String]] = [:]

  package func name(of providerID: String) -> String {
    AgentNaming.name(of: providerID, names: names)
  }

  /// `nil` for the agent's default model. An alias — `opus` — is named after the model it stands
  /// for, whatever its case.
  package func model(of agent: SessionAgentConfiguration) -> String? {
    agent.modelID.map { id in
      let names = models[agent.providerID]
      return names?[id] ?? names?[id.lowercased()] ?? id
    }
  }

  package func label(_ agent: SessionAgentConfiguration, separator: String = " · ") -> String {
    let name = name(of: agent.providerID)
    return model(of: agent).map { "\(name)\(separator)\($0)" } ?? name
  }
}
