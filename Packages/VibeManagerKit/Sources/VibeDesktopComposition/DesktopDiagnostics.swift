import Foundation
import VibeApplication
import VibePersistence
import VibePresentation
import VibeProcess
import VibeTerminal

/// What Help › Export Diagnostics gathers on Windows and Linux (#905), as `AppEnvironment.snapshot`
/// does on the Mac: the application's logs and the state of its files, and on Windows what the
/// system recorded about its crashes. Read when asked; nothing is sent.
struct DesktopDiagnostics: Sendable {
  let data: DesktopDataLocation
  let location: DiagnosticsLocation
  let diagnostics: Diagnostics
  let runtime: FileSessionRuntimeStateStore
  let supervisor: HostedTerminalSupervisor
  let hostEnabled: Bool
  let environment: [String: String]

  @MainActor
  func snapshot(of model: AppModel) async -> DiagnosticSnapshot {
    diagnostics.flush()
    let facts = ApplicationFacts.current()
    let runtime = await self.runtime.read()
    var store = DiagnosticsCollector.store(
      storeURL: data.store, notesDirectory: data.notes, statuses: model.sessions.map(\.status))
    store.terminalHistoryBytes = await model.terminals?.scrollbackByteCount() ?? 0
    // Off the main thread: megabytes of lines, each read and dated.
    let logs = await Task.detached { [location] in DiagnosticsCollector.logs(in: location) }.value
    return DiagnosticSnapshot(
      createdAt: Date(),
      application: DiagnosticSnapshot.Application(
        version: DiagnosticVersion(facts.version), build: DiagnosticVersion(facts.build),
        operatingSystem: DiagnosticVersion(facts.operatingSystem),
        architecture: facts.architecture == "arm64" ? "arm64" : "x86_64",
        signature: facts.signature.diagnosticToken,
        teamIdentifier: facts.teamIdentifier.flatMap(DiagnosticVersion.init),
        hardenedRuntime: facts.hardenedRuntime),
      settings: DiagnosticSnapshot.Settings(
        quitBehavior: model.quitBehavior.diagnosticToken,
        confirmsStoppingRunningAgent: model.confirmsStoppingRunningAgent,
        verboseDiagnostics: model.detailedLog?.isOn ?? false,
        isolatedData: data.defaultsSuite != nil, terminalHost: hostEnabled),
      agents: model.agentDiagnostics.map(DiagnosticSnapshot.Agent.init),
      store: store,
      runtime: DiagnosticSnapshot.Runtime(
        phase: runtime?.phase.diagnosticToken, updatedAt: runtime?.updatedAt,
        recordedSessions: runtime?.sessions.count ?? 0,
        previousShutdown: model.previousShutdownVerdict,
        host: await supervisor.diagnosticReport(),
        sessionsRunningInApplication: model.launcher?.inProcessRunningCount ?? 0),
      logs: logs,
      crashReports: await crashReports())
  }

  private func crashReports() async -> [DiagnosticSnapshot.Attachment] {
    #if os(Windows)
      let root =
        environment.first { $0.key.caseInsensitiveCompare("SystemRoot") == .orderedSame }?.value
        ?? "C:\\Windows"
      // `wevtutil` does not start without it.
      let variables = environment.merging(["SystemRoot": root]) { given, _ in given }
      let result = try? await BoundedProcess.run(
        BoundedProcessRequest(
          executablePath: root + "\\System32\\wevtutil.exe",
          arguments: WindowsErrorReports.arguments, environment: variables,
          timeout: .seconds(15), outputByteLimit: 16 * 1024 * 1024))
      return [
        WindowsErrorReports.attachment(
          events: result?.exitCode == 0 ? result?.standardOutput : nil)
      ]
    #else
      return []
    #endif
  }
}
