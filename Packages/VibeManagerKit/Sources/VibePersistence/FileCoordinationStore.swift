import Foundation
import VibeApplication
import VibeDomain

/// What coordinators asked for (#352), beside the store: `Coordination/wakes.json` for the wake-ups
/// the coordinators wait for.
///
/// A document that cannot be read is an empty one: it held a wake-up the coordinator can ask
/// again. It is replaced at the next write.
public actor FileCoordinationStore: CoordinationStore {
  private let obligationsURL: URL
  private let document: JSONDocument<[String: CoordinationWake]>

  public init(directory: URL) {
    obligationsURL = directory.appendingPathComponent("obligations.json")
    document = JSONDocument(
      url: directory.appendingPathComponent("wakes.json", isDirectory: false))
  }

  private func readObligations() throws -> [String: [CoordinationObligation]] {
    do {
      let data = try Data(contentsOf: obligationsURL)
      return try JSONDecoder().decode([String: [CoordinationObligation]].self, from: data)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return [:]
    }
  }

  private func writeObligations(_ stored: [String: [CoordinationObligation]]) throws {
    try AtomicFileWriter.write(JSONEncoder().encode(stored), to: obligationsURL)
  }

  public func obligations(for coordinator: SessionID) throws -> [CoordinationObligation] {
    try readObligations()[coordinator.description] ?? []
  }

  public func record(_ obligation: CoordinationObligation, for coordinator: SessionID) throws {
    var stored = try readObligations()
    stored[coordinator.description, default: []].append(obligation)
    try writeObligations(stored)
  }

  public func updateObligation(
    _ id: UUID, for coordinator: SessionID, validation: CoordinationBuildValidation?,
    evidence: String?
  ) throws {
    var stored = try readObligations()
    let key = coordinator.description
    guard let index = stored[key]?.firstIndex(where: { $0.id == id }) else {
      throw CoordinationRefusal.invalidArgument("Unknown obligation ID.")
    }
    if let validation { stored[key]?[index].validation = validation }
    if let evidence { stored[key]?[index].evidence = evidence }
    try writeObligations(stored)
  }

  public func wakes() -> [SessionID: CoordinationWake] {
    let stored = document.read() ?? [:]
    var wakes: [SessionID: CoordinationWake] = [:]
    for (key, wake) in stored {
      guard let uuid = UUID(uuidString: key) else { continue }
      wakes[SessionID(rawValue: uuid)] = wake
    }
    return wakes
  }

  public func setWake(_ wake: CoordinationWake?, for coordinator: SessionID) {
    var stored = document.read() ?? [:]
    stored[coordinator.rawValue.uuidString] = wake
    document.write(stored)
  }
}

/// Settings › Coordination: a preference of this Mac (#352).
@MainActor
public final class UserDefaultsCoordinationPreferences: CoordinationPreferences {
  private let defaults: UserDefaults
  private let limitKey = "coordination.maximumRunningChildren.v1"

  public init(suiteName: String? = nil) {
    defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
  }

  public var maximumRunningChildren: Int {
    get {
      let stored = defaults.object(forKey: limitKey) as? Int
      return stored.map {
        min(
          max($0, CoordinationLimits.runningChildren.lowerBound),
          CoordinationLimits.runningChildren.upperBound)
      } ?? CoordinationLimits.defaultRunningChildren
    }
    set { defaults.set(newValue, forKey: limitKey) }
  }

  private let compactsKey = "coordination.compactsCoordinators.v1"

  /// On until the user turns it off.
  public var compactsCoordinators: Bool {
    get { defaults.object(forKey: compactsKey) as? Bool ?? true }
    set { defaults.set(newValue, forKey: compactsKey) }
  }

  private let artifactsKey = "coordination.childrenPublishArtifacts.v1"

  /// Off until the user turns it on.
  public var childrenPublishArtifacts: Bool {
    get { defaults.bool(forKey: artifactsKey) }
    set { defaults.set(newValue, forKey: artifactsKey) }
  }
}
