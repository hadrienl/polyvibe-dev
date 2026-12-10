import Foundation
import VibeDomain

/// What the launcher tells a session's side terminals (#43): they belong to the session, so they
/// follow what happens to its agent.
@MainActor
public protocol SessionSideTerminals: AnyObject {
  /// The session's agent was started: a drawer that was on screen when the session was closed
  /// comes back with it.
  func sessionStarted(_ id: SessionID) async
  /// The session's agent was taken back from the terminal host after a relaunch: so are the side
  /// terminals it kept running.
  func sessionAdopted(_ id: SessionID) async
  /// The session is closing, or archived: its side terminals are written down, then stopped.
  func shutDown(_ id: SessionID) async
  /// The session is left running in the terminal host as the application quits: its side
  /// terminals stay there with it, written down in case the host does not last.
  func handOff(_ id: SessionID) async
}
