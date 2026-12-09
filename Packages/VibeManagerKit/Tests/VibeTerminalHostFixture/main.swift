import Foundation
import VibeApplication
import VibePersistence
import VibeTerminal

// The terminal host, run the way the application's binary runs it, with the two differences a test
// needs: any process of the same user may connect — the test binary and this one are signed
// differently — and the idle grace period is short enough to be waited out. Given
// `--log-directory`, it writes `host.jsonl` there, as the application's host does.
// `--probe-full-disk-access` makes the fixture answer as the application's binary does, from a
// witness the test controls rather than from the real permission of whoever runs the tests.
// Side terminals are started through the binary that runs the host, as the application's are.
//
// `--verify-executable` has the host require of its client what the application's binary requires
// outside the Mac: the same user running this very file (#502). `--probe <directory>` makes the
// fixture a client instead: it reaches the host of that directory as the application would, with
// the same requirement of the host, prints what it found, and leaves the host as it was.
#if !os(Windows)
  ControllingTerminal.runIfRequested()
  ControllingTerminal.useTrampoline(at: CommandLine.arguments[0])
#endif
#if canImport(Darwin)
  FullDiskAccessProbeCommand.runIfRequested(
    probe: TCCFullDiskAccessProbe(
      witnessPath: ProcessInfo.processInfo.environment["TMPDIR", default: "/tmp"]
        + "/vibe-fda-witness"))
#endif
let arguments = CommandLine.arguments

if let index = arguments.firstIndex(of: "--probe"), index + 1 < arguments.count {
  let location = TerminalHostLocation(directory: URL(fileURLWithPath: arguments[index + 1]))
  let verifier: any TerminalHostPeerVerifier =
    arguments.contains("--verify-executable")
    ? TerminalHost.defaultVerifier() : SameUserPeerVerifier()
  let supervisor = HostedTerminalSupervisor(
    configuration: HostedTerminalSupervisor.Configuration(
      location: location, launcher: nil, verifier: verifier, replyTimeout: .seconds(30)))
  // The top level stays synchronous: the host below parks the main thread for good.
  Task {
    let outcome: String
    switch await supervisor.reconnect() {
    case .connected(_, let sessions): outcome = "connected \(sessions.count)"
    case .absent: outcome = "absent"
    case .unavailable: outcome = "unavailable"
    case .refused: outcome = "refused"
    }
    // Left as it was found: whatever runs there keeps running.
    await supervisor.relinquish(keepRunning: true)
    FileHandle.standardOutput.write(Data((outcome + "\n").utf8))
    exit(0)
  }
  dispatchMain()
}

guard let index = arguments.firstIndex(of: TerminalHost.argument), index + 1 < arguments.count
else {
  FileHandle.standardError.write(Data("usage: \(TerminalHost.argument) <directory>\n".utf8))
  exit(64)
}
var diagnostics = Diagnostics.disabled
if let logIndex = arguments.firstIndex(of: TerminalHost.logDirectoryArgument),
  logIndex + 1 < arguments.count
{
  diagnostics =
    Diagnostics.standard(
      location: DiagnosticsLocation(
        directory: URL(fileURLWithPath: arguments[logIndex + 1], isDirectory: true)),
      origin: .host
    ).0
}
let location = TerminalHostLocation(directory: URL(fileURLWithPath: arguments[index + 1]))
// `--idle-grace-seconds <n>`: a host a test reaches several times, from clients it refuses too,
// waits longer than the usual half second before it leaves.
var idleGracePeriod = Duration.milliseconds(500)
if let graceIndex = arguments.firstIndex(of: "--idle-grace-seconds"),
  graceIndex + 1 < arguments.count, let seconds = Int(arguments[graceIndex + 1])
{
  idleGracePeriod = .seconds(seconds)
}
TerminalHost.run(
  at: location,
  configuration: TerminalHostServer.Configuration(
    verifier: arguments.contains("--verify-executable")
      ? TerminalHost.defaultVerifier() : SameUserPeerVerifier(),
    idleGracePeriod: idleGracePeriod,
    diagnostics: diagnostics,
    // Granted when the test leaves a witness beside the socket.
    fullDiskAccess: TCCFullDiskAccessProbe(
      witnessPath: location.directory.appendingPathComponent("fda-witness").path)
  )
)
