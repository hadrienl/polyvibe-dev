import VibeApplication
import VibeDomain
import VibeProcess

/// Each session's agent, known by its number and by when it started, read as soon as the launcher
/// knows it: a number read again when a bridge connects could already be another process's. The
/// Mac's composition keeps the same (`AppEnvironment`).
@MainActor
final class AgentProcessRegistry {
  private var processes: [SessionID: SessionProcess] = [:]

  func record(_ id: SessionID, _ pid: Int32) {
    guard let entry = ProcessAncestry.entry(of: pid) else { return }
    processes[id] = SessionProcess(
      sessionID: id, processIdentifier: pid,
      startedAt: ProcessStartTime(
        seconds: entry.startSeconds, microseconds: entry.startMicroseconds))
  }

  /// The processes answering for an aside now, one at most by session (#677).
  private var asideProcesses: [SessionID: SessionProcess] = [:]
  var asides: [SessionProcess] { Array(asideProcesses.values) }

  func recordAside(_ id: SessionID, _ pid: Int32?) {
    asideProcesses[id] = pid.flatMap { pid in
      ProcessAncestry.entry(of: pid).map {
        SessionProcess(
          sessionID: id, processIdentifier: pid,
          startedAt: ProcessStartTime(
            seconds: $0.startSeconds, microseconds: $0.startMicroseconds),
          caller: .aside)
      }
    }
  }

  /// The agent the launcher says is running, as it was when it started; one never recorded is not
  /// trusted.
  func process(_ id: SessionID, _ pid: Int32) -> SessionProcess? {
    guard let process = processes[id], process.processIdentifier == pid else { return nil }
    return process
  }
}
