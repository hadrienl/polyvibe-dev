import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibePersistence
import VibePresentation

@testable import VibeDesktopComposition

/// The detailed log (#905), on the application composed for real.
@MainActor
@Suite("The detailed log", .timeLimit(.minutes(2)))
struct DetailedLogTests {
  private struct Line {
    let name: String
    let fields: [String: Any]
  }

  /// The log as it is on the disk now, without asking for it to be written.
  private func lines(_ environment: DesktopEnvironment) -> [Line] {
    let url = environment.dataDirectory.appendingPathComponent("Logs/app.jsonl")
    return ((try? Data(contentsOf: url)) ?? Data()).split(separator: 0x0A).compactMap {
      let object = try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]
      guard let name = object?["name"] as? String else { return nil }
      return Line(name: name, fields: object?["fields"] as? [String: Any] ?? [:])
    }
  }

  private func toggle(_ environment: DesktopEnvironment, _ isOn: Bool) throws {
    let rows = SettingsForm.sections(of: .privacy, model: environment.appModel).flatMap(\.rows)
    let row = try #require(rows.first { $0.id == "detailed-log" })
    guard case .toggle(let shown, let set) = row.control else {
      Issue.record("Not a toggle")
      return
    }
    #expect(shown == !isOn)
    set(isOn)
  }

  @Test("Off at first, it keeps the steps and the states once on, and stops when off")
  func steps() async throws {
    let (environment, _, cleanUp) = try await SidebarPresentationTests.environment(count: 3)
    defer { cleanUp() }
    let model = environment.appModel
    let menus = DesktopMenus(
      model: model, surfaces: .all, openURL: { _ in }, diagnostics: environment.diagnostics)
    _ = menus.resolve()
    menus.perform("next-session")
    environment.diagnostics.flush()
    #expect(!lines(environment).contains { $0.name.hasPrefix("ui.") })

    try toggle(environment, true)
    #expect(model.detailedLog?.isOn == true)
    #expect(lines(environment).filter { $0.name == "session.state" }.count == 3)
    _ = menus.resolve()
    menus.perform("next-session")
    // Read at once: a crash here would find both lines in the file.
    let steps = lines(environment).filter { $0.name == "ui.command" }
    #expect(steps.map { $0.fields["phase"] as? String } == ["began", "ended"])
    #expect(steps.allSatisfy { $0.fields["command"] as? String == "next-session" })
    let deadline = ContinuousClock.now + .seconds(25)
    while lines(environment).filter({ $0.name == "ui.selected" }).count < 2 {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(25))
    }

    // Kept for the next launch without waiting for the application to quit.
    let kept = try #require(UserDefaults(suiteName: environment.defaultsSuite))
    #expect(kept.bool(forKey: "DiagnosticsVerbose"))

    let url = environment.dataDirectory.appendingPathComponent("Logs/app.jsonl")
    let text = try String(contentsOf: url, encoding: .utf8)
    for session in model.sessions {
      #expect(!text.contains(session.name))
      #expect(!text.contains(session.id.rawValue.uuidString))
    }

    try toggle(environment, false)
    _ = menus.resolve()
    menus.perform("next-session")
    environment.diagnostics.flush()
    #expect(lines(environment).filter { $0.name == "ui.command" }.count == 2)
    await environment.shutdown(keepingAgentsRunning: false)
  }

  private final class Keeper: CrashFileKeeper {
    var folder: URL?
    var keeping = CrashFileKeeping.helper
    func start(in folder: URL) -> CrashFileKeeping {
      self.folder = keeping == .refused ? nil : folder
      return keeping
    }
    func stop() { folder = nil }
  }

  private func row(_ environment: DesktopEnvironment) throws -> SettingsRow {
    let rows = SettingsForm.sections(of: .privacy, model: environment.appModel).flatMap(\.rows)
    return try #require(rows.first { $0.id == "detailed-log" })
  }

  @Test("The crash files are kept while it is on only, are said, and never go in the export")
  func crashFiles() async throws {
    let keeper = Keeper()
    let (environment, sidebar, cleanUp) = try await SidebarPresentationTests.environment(
      count: 1, crashKeeper: keeper)
    defer { cleanUp() }
    let model = environment.appModel
    let folder = environment.dataDirectory.appendingPathComponent("CrashDumps", isDirectory: true)
    #expect(keeper.folder == nil)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(try row(environment).buttons.map(\.isEnabled) == [false])
    #expect((try row(environment).detail?.string ?? "").contains("fragments of your sessions"))

    try toggle(environment, true)
    #expect(keeper.folder?.path == folder.path)
    #expect(FileManager.default.fileExists(atPath: folder.path))
    // The user alone reads it, already: nothing is left to repair.
    #expect(DataDirectoryPermissions.repair([folder]).isEmpty)
    try Data("fragment".utf8).write(to: folder.appendingPathComponent("Polyvibe-1.dmp"))
    #expect(try row(environment).buttons.map(\.isEnabled) == [true])

    let questions = WindowQuestions(model: model, sidebar: sidebar)
    let menus = DesktopMenus(model: model, surfaces: .diagnostics, openURL: { _ in })
    _ = menus.resolve()
    menus.perform("export-diagnostics")
    let deadline = ContinuousClock.now + .seconds(25)
    while questions.current == nil {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(questions.current?.message.contains("crash files are not included") == true)
    let files = try #require(model.diagnosticsExport).files
    #expect(!files.contains { $0.name.contains(".dmp") || $0.text.contains("fragment") })
    model.endDiagnosticsExport()

    try toggle(environment, false)
    #expect(keeper.folder == nil)
    #expect(!FileManager.default.fileExists(atPath: folder.path))

    // Without its helper, a file may still come, and is spoken of. The log says it.
    #expect(!lines(environment).contains { $0.name == "crashFiles.noHelper" })
    keeper.keeping = .systemAlone
    try toggle(environment, true)
    #expect((try row(environment).detail?.string ?? "").contains("crash file"))
    #expect(lines(environment).contains { $0.name == "crashFiles.noHelper" })
    try toggle(environment, false)

    // Refused by the system: no file is spoken of.
    keeper.keeping = .refused
    try toggle(environment, true)
    #expect(!(try row(environment).detail?.string ?? "").contains("crash file"))
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("Where the system keeps no crash file, none is spoken of")
  func noCrashFiles() async throws {
    let (environment, _, cleanUp) = try await SidebarPresentationTests.environment(count: 1)
    defer { cleanUp() }
    try toggle(environment, true)
    #expect(try row(environment).buttons.isEmpty)
    #expect(!(try row(environment).detail?.string ?? "").contains("crash file"))
    let folder = environment.dataDirectory.appendingPathComponent("CrashDumps")
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    await environment.shutdown(keepingAgentsRunning: false)
  }

  @Test("A command of the menus is said by a word of the source, never by what it carries")
  func commands() async throws {
    let (environment, _, cleanUp) = try await SidebarPresentationTests.environment(count: 3)
    defer { cleanUp() }
    let menus = DesktopMenus(model: environment.appModel, surfaces: .all, openURL: { _ in })
    for item in DesktopMenusTests.flatten(menus.resolve()) {
      if case .action = item.kind {
        #expect(DetailedLog.command(item.id).rawValue != "other", "\(item.id) is not named")
      }
    }
    #expect(DetailedLog.command("session-3").rawValue == "session")
    #expect(DetailedLog.command("client-project").rawValue == "other")
    await environment.shutdown(keepingAgentsRunning: false)
  }
}
