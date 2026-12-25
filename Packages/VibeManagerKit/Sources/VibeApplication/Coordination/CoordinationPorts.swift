import Foundation
import VibeDomain

/// The user's settings for coordination (#352).
@MainActor
public protocol CoordinationPreferences: AnyObject {
  /// How many children of one coordinator may run at once.
  var maximumRunningChildren: Int { get set }
  /// Whether the application compacts a coordinator's conversation at rest (#690).
  var compactsCoordinators: Bool { get set }
  /// Whether every child is given the tool that publishes artifacts, whatever its coordinator
  /// asked (#725). Off: a child gets it when its coordinator asks for it.
  var childrenPublishArtifacts: Bool { get set }
}

public enum CoordinationLimits {
  public static let defaultRunningChildren = 3
  public static let runningChildren = 1...10
}

/// A wake-up a coordinator asked for (#352).
public struct CoordinationWake: Hashable, Codable, Sendable {
  public let date: Date
  public let reason: String

  public init(date: Date, reason: String) {
    self.date = date
    self.reason = reason
  }
}

/// Where the wake-ups are kept, beside the store (#352).
public protocol CoordinationStore: Sendable {
  func obligations(for coordinator: SessionID) async throws -> [CoordinationObligation]
  func record(_ obligation: CoordinationObligation, for coordinator: SessionID) async throws
  func updateObligation(
    _ id: UUID, for coordinator: SessionID, validation: CoordinationBuildValidation?,
    evidence: String?) async throws
  func wakes() async -> [SessionID: CoordinationWake]
  func setWake(_ wake: CoordinationWake?, for coordinator: SessionID) async
}

/// A commitment that survives the coordinator's conversation and agent changes.
public struct CoordinationObligation: Codable, Equatable, Sendable {
  public let id: UUID
  public let destination: SessionID
  public let source: SessionID?
  public let commit: String?
  public let action: String
  public var validation: CoordinationBuildValidation?
  public var evidence: String?

  public init(destination: SessionID, source: SessionID?, commit: String?, action: String) {
    id = UUID()
    self.destination = destination
    self.source = source
    self.commit = commit
    self.action = action
  }

  public func concerns(_ session: SessionID) -> Bool {
    evidence == nil && (destination == session || source == session)
  }
}

public struct CoordinationBuildValidation: Codable, Equatable, Sendable {
  public let buildSHA: String
  public let confirmation: String

  public init(buildSHA: String, confirmation: String) {
    self.buildSHA = buildSHA
    self.confirmation = confirmation
  }
}
