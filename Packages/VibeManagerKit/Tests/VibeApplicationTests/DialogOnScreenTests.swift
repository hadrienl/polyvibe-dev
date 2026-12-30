import Foundation
import Testing
import VibeDomain

@testable import VibeApplication

private let t1 = Date(timeIntervalSince1970: 4_000_000)

/// Reports permissions as Codex does — before their dialog is drawn — and says, on its terminal,
/// which dialog it draws: `start:` quotes the start of a command, `whole:` all of it, `file:` a
/// file a patch writes to. A patch writes to the files of its payload, in `/p`.
private struct CodexLikeDecoder: AgentSignalDecoding {
  let approvalAnswerKeys: Set<[UInt8]> = [[0x79], [0x0D]]

  var answerKeymap: (any AgentAnswerKeymap)? {
    ScreenKeymap()
  }

  var readsTerminalNotifications: Bool {
    true
  }

  func signal(for event: AgentActivityEvent) -> AgentSignal? {
    switch event.name {
    case "start": return .channelConfirmed
    case "ask":
      let command = event.payload.map { String(decoding: $0, as: UTF8.self) } ?? ""
      return .questionAsked(
        .approval, tool: "Bash",
        notice: AgentRequestNotice(
          content: .permission(
            AgentToolPermission(tool: .shell, toolName: "Bash", subject: command)),
          reference: AgentToolReference(tool: "Bash", subject: command), isShown: false))
    case "patch":
      let files = event.payload.map { String(decoding: $0, as: UTF8.self) } ?? ""
      return .questionAsked(
        .approval, tool: "apply_patch",
        notice: AgentRequestNotice(
          content: .permission(
            AgentToolPermission(
              tool: .patch, toolName: "apply_patch", subject: files, workingDirectory: "/p")),
          reference: AgentToolReference(tool: "apply_patch", subject: files), isShown: false))
    case "mcp":
      return .questionAsked(
        .approval, tool: "mcp__echo_box__write_note",
        notice: AgentRequestNotice(
          content: .permission(
            AgentToolPermission(
              tool: .mcp(server: "echo_box", tool: "write_note"),
              toolName: "mcp__echo_box__write_note", subject: nil)),
          reference: AgentToolReference(tool: "mcp__echo_box__write_note"), isShown: false))
    // A tool ran, which one is not said: Codex's `PostToolUse`.
    case "done": return .questionResolved
    default: return nil
    }
  }

  func signal(forTerminalNotification message: String) -> AgentSignal? {
    if message.hasPrefix("start:") {
      return .dialogDrawn(AgentDrawnDialog(.commandStart(String(message.dropFirst(6)))))
    }
    if message.hasPrefix("whole:") {
      return .dialogDrawn(AgentDrawnDialog(.command(String(message.dropFirst(6)))))
    }
    if message.hasPrefix("server:") {
      return .dialogDrawn(AgentDrawnDialog(.server(String(message.dropFirst(7)))))
    }
    if message.hasPrefix("file:") {
      return .dialogDrawn(AgentDrawnDialog(.file(String(message.dropFirst(5)))))
    }
    // A tool waiting for review, which one not said: Antigravity's status line (#541).
    if message == "permission" {
      return .dialogAnnounced(AgentTerminalPrompt(kind: .permission, message: nil))
    }
    // A server's form, which no hook reports: Codex's "Approval requested by <server>".
    if message.hasPrefix("form:") {
      let server = String(message.dropFirst(5))
      return .dialogDrawn(
        AgentDrawnDialog(.server(server)),
        otherwise: AgentTerminalPrompt(kind: .form, message: "Approval requested by \(server)"))
    }
    return nil
  }
}

/// Reads the command a dialog shows from its `$ ` line and the `> ` ones under it, a patch's paths from its `Destination: `
/// lines, an MCP tool from a `tool: <server> <tool>` line, Computer Use asking for an app, which
/// no hook reports, from a `computer: <app>` line, and allows with `y`.
private struct ScreenKeymap: AgentAnswerKeymap {
  func answers(for content: AgentRequestContent) -> Set<AgentAnswerKind> {
    [.allowOnce, .deny]
  }

  func keystrokes(
    for answer: AgentAnswer, to content: AgentRequestContent, screen: AgentDialogScreen?
  ) -> [[UInt8]]? {
    answer == .allowOnce ? [[0x79]] : [[0x1B]]
  }

  var readsRequestOnScreen: Bool {
    true
  }

  func drawnDialog(onScreen text: String) -> AgentDrawnDialog? {
    let lines = text.split(separator: "\n")
    if let app = Self.computerUseApp(onScreen: text) {
      return AgentDrawnDialog(.computerUse(server: "cua", tool: "js", app: app))
    }
    if let line = lines.last(where: { $0.hasPrefix("tool: ") }) {
      let names = line.dropFirst(6).split(separator: " ")
      return AgentDrawnDialog(.mcpTool(server: String(names[0]), tool: String(names[1])))
    }
    if let first = lines.lastIndex(where: { $0.hasPrefix("$ ") }) {
      let command = [lines[first]] + lines[(first + 1)...].prefix { $0.hasPrefix("> ") }
      return AgentDrawnDialog(
        .shownCommand(command.map { String($0.dropFirst(2)) }.joined(separator: "\n")))
    }
    let paths = lines.filter { $0.hasPrefix("Destination: ") }.map {
      String($0.dropFirst("Destination: ".count))
    }
    return paths.isEmpty ? nil : AgentDrawnDialog(.patch(Set(paths)))
  }

  /// `cut: <lines>`: the terminal is too short for the dialog.
  func linesOfCutDialog(onScreen text: String) -> Int? {
    text.split(separator: "\n").last(where: { $0.hasPrefix("cut: ") }).flatMap {
      Int($0.dropFirst(5))
    }
  }

  func unreportedRequest(onScreen text: String) -> AgentRequestNotice? {
    Self.computerUseApp(onScreen: text).map { app in
      AgentRequestNotice(
        content: .permission(
          AgentToolPermission(tool: .mcp(server: "cua", tool: "js"), toolName: "js", subject: app)),
        reference: AgentToolReference(tool: "mcp__cua__js"), isShown: true)
    }
  }

  static func computerUseApp(onScreen text: String) -> String? {
    text.split(separator: "\n").last(where: { $0.hasPrefix("computer: ") }).map {
      String($0.dropFirst(10))
    }
  }

  /// `trust: <folder>`: the folder's trust, asked as the CLI starts.
  func startupDialog(onScreen text: String) -> AgentTerminalPrompt? {
    text.split(separator: "\n").last(where: { $0.hasPrefix("trust: ") }).map {
      AgentTerminalPrompt(kind: .trust, message: String($0.dropFirst(7)))
    }
  }

  /// `› ` alone on the last line: the prompt, waiting for words.
  func showsPromptAtRest(onScreen text: String) -> Bool {
    text.split(separator: "\n").last == "› "
  }
}

/// The screen a terminal shows, which a test changes.
private actor Screen {
  var text: String?

  func show(_ text: String?) {
    self.text = text
  }
}

private actor Count {
  var value = 0

  func add() {
    value += 1
  }
}

/// The rows a terminal was asked to take, and how many times it was given its size back.
private actor Heights {
  var asked: [Int] = []
  var restored = 0

  func ask(_ rows: Int) {
    asked.append(rows)
  }

  func restore() {
    restored += 1
  }
}

private actor Written {
  var bytes: [[UInt8]] = []

  func append(_ step: [UInt8]) {
    bytes.append(step)
  }
}

private struct Fixture {
  let logs = ScriptedActivityLogs()
  let tracker: TrackAgentActivity
  let store = MemoryActivityStore()
  let screen = Screen()
  let written = Written()
  let answer: AnswerAgentRequest
  let id = SessionID()

  init(
    clock: TestClock? = nil,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in
      try await Task.sleep(for: .seconds(3600))
    }
  ) {
    tracker = TrackAgentActivity(
      logs: logs, store: store, now: { clock?.now ?? t1 }, sleep: sleep,
      persistenceDelay: .seconds(3600))
    let screen = screen
    let written = written
    answer = AnswerAgentRequest(
      tracker: tracker,
      write: { _, bytes in
        await written.append(bytes)
        return true
      },
      screen: { _ in await screen.text },
      // Gives the thread up: a loop that polls the screen never would, and on a runner with few
      // cores it would keep the test that changes the screen from ever running.
      sleep: { _ in await Task.yield() })
  }

  func start() async {
    await tracker.processStarted(id, decoder: CodexLikeDecoder())
    #expect(await following(logs, id))
    await logs.write("start", at: t1, for: id)
    #expect(await eventually(tracker, id) { $0?.source == .structured })
  }

  /// The agent asks to run `command` — or to write to `files`, one per line — its report read at
  /// once.
  func ask(_ command: String, event: String = "ask") async -> AgentRequestID {
    let count = await tracker.state(for: id)?.requests.count ?? 0
    await logs.write(event, at: t1, for: id, payload: command)
    #expect(await eventually(tracker, id) { $0?.requests.count == count + 1 })
    return await tracker.state(for: id)?.requests.last?.id
      ?? AgentRequestID(sessionID: id, key: "none")
  }

  /// Returns once the end of the log has been asked for: the answer is waiting for it.
  func endAsked() async {
    while await logs.endsAsked[id] == nil, !Task.isCancelled { await Task.yield() }
  }

  func answering(_ request: AgentRequestID) async -> AgentRequestAnswering? {
    await tracker.answering(for: id)[request]
  }
}

@Suite("Which request a dialog is, read off the screen (#283)", .timeLimit(.minutes(2)))
struct DialogOnScreenTests {
  // MARK: - What a dialog shows

  @Test("Hooks silent past a start, the prompt at rest on screen: nothing waits on the user")
  func promptAtRest() async throws {
    let clock = TestClock(t1)
    let fixture = Fixture(clock: clock)
    await fixture.tracker.processStarted(fixture.id, decoder: CodexLikeDecoder())
    clock.advance(11)
    await fixture.tracker.tick()
    let guessed = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    #expect(guessed.id.key == "startup")
    // A dialog on screen, of no kind the keymap knows: the guess stands.
    await fixture.screen.show("Do you trust this folder?\n› 1. Yes")
    await fixture.answer.readStartupDialog(guessed.id)
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.count == 1)
    // The prompt: no dialog held the hooks back.
    await fixture.screen.show("Resumed.\n› ")
    await fixture.answer.readStartupDialog(guessed.id)
    let state = await fixture.tracker.state(for: fixture.id)
    #expect(state?.requests.isEmpty == true)
    #expect(state?.activity == .idle)
  }

  @Test("A dialog of the start is read while it waits: drawn late, then gone once answered")
  func startupDialogFollowed() async throws {
    let clock = TestClock(t1)
    let fixture = Fixture(clock: clock)
    await fixture.tracker.processStarted(fixture.id, decoder: CodexLikeDecoder())
    clock.advance(11)
    await fixture.tracker.tick()
    let guessed = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    // Nothing drawn yet, as a resumed session restores its conversation.
    await fixture.screen.show("Resuming…")
    let following = Task { await fixture.answer.followStartupDialog(guessed.id) }
    await fixture.screen.show("trust: /p")
    let trust = AgentRequestContent.inTerminal(AgentTerminalPrompt(kind: .trust, message: "/p"))
    #expect(await eventually(fixture.tracker, fixture.id) { $0?.requests.first?.content == trust })
    // Answered in the terminal, by a key the tracker never saw: the prompt takes the card away.
    await fixture.screen.show("Resumed.\n› ")
    await following.value
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.isEmpty == true)
    #expect(await !fixture.tracker.waitsOnStartupDialog(guessed.id))
  }

  /// The screen of Codex 0.180 under Windows (`trust_directory.rs`).
  @Test("A question of the start is read off the screen, a resumed conversation is not (#915)")
  func startupDialogDrawn() async throws {
    let trust = """
        Folder access
        C:\\Example\\Project

        Trust this folder? Codex can read, edit, and run files here,
        subject to your permission settings.

      › 1. Trust and continue
        2. Quit

        enter continue and create sandbox · esc quit
      """
    let resumed = "› 1. Fix the bug\n  2. Add tests\n\n• Done."
    let fixture = Fixture()
    await fixture.tracker.processStarted(fixture.id, decoder: CodexLikeDecoder())
    // The conversation restored, its prompt not drawn yet, then drawn: nothing waits.
    for screen in ["", "Resuming…", resumed, resumed + "\n\n› ", trust + "\n› "] {
      #expect(await !fixture.tracker.startupDialogDrawn(screen, in: fixture.id), "\(screen)")
    }
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.isEmpty == true)
    #expect(await fixture.tracker.showsStartupDialog(trust, in: fixture.id))
    #expect(await fixture.tracker.startupDialogDrawn(trust, in: fixture.id))
    let asked = await fixture.tracker.state(for: fixture.id)?.requests ?? []
    #expect(asked.map(\.id.key) == ["startup"])
    // Read again: the same request, not another.
    #expect(await !fixture.tracker.startupDialogDrawn(trust, in: fixture.id))
    #expect(await fixture.tracker.state(for: fixture.id)?.requests == asked)
  }

  @Test("A start that drew no dialog waits on none: the guess shows once one is (#474)")
  func startStillDrawing() async throws {
    let clock = TestClock(t1)
    let fixture = Fixture(clock: clock)
    await fixture.tracker.processStarted(fixture.id, decoder: CodexLikeDecoder())
    clock.advance(11)
    await fixture.tracker.tick()
    let guessed = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    // A busy Mac, dozens of sessions resumed at once: the agent has drawn nothing yet, then its
    // banner, and its hooks have not spoken.
    await fixture.screen.show("\n   \n")
    #expect(await !fixture.answer.readStartupDialog(guessed.id))
    await fixture.screen.show(" ▐▛███▜▌   Claude Code v2.1.319\n▝▜█████▛▘  Opus 5.5\n  ~/p")
    #expect(await !fixture.answer.readStartupDialog(guessed.id))
    let drawn = Count()
    let following = Task {
      await fixture.answer.followStartupDialog(guessed.id) { await drawn.add() }
    }
    #expect(await fixture.tracker.waitsOnStartupDialog(guessed.id))
    #expect(await drawn.value == 0)
    // A dialog drawn at last, of no kind the keymap knows: now one waits on the user.
    await fixture.screen.show("Resume from a summary?\n\n❯ 1. Yes\n  2. No")
    #expect(await eventually { await drawn.value == 1 })
    await fixture.screen.show("Resumed.\n› ")
    await following.value
    #expect(await drawn.value == 1)
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.isEmpty == true)
  }

  @Test("A dialog of a start worded as no version known waits on the user all the same")
  func unknownStartupDialog() async throws {
    let clock = TestClock(t1)
    let fixture = Fixture(clock: clock)
    await fixture.tracker.processStarted(fixture.id, decoder: CodexLikeDecoder())
    clock.advance(11)
    await fixture.tracker.tick()
    let guessed = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    for hint in [
      "enter to confirm · esc to cancel", "Enter to confirm · Esc to go back",
      "↑/↓ to navigate · Enter to confirm · Esc to cancel", "enter to confirm ·\n esc to cancel",
    ] {
      await fixture.screen.show(" Some new question?\n\n ❯ No\n   Yes\n\n \(hint)\n\n")
      #expect(await fixture.answer.readStartupDialog(guessed.id), "\(hint)")
    }
    #expect(await fixture.tracker.waitsOnStartupDialog(guessed.id))
    // The words of a conversation being restored, no prompt under them yet.
    await fixture.screen.show("⏺ Press enter to confirm · esc to cancel, then go on.")
    #expect(await !fixture.answer.readStartupDialog(guessed.id))
    await fixture.screen.show("⏺ The hint reads:\n  enter to confirm · esc to cancel")
    #expect(await !fixture.answer.readStartupDialog(guessed.id))
  }

  @Test("A wrapped command is the command, however the terminal broke its lines")
  func wrappedCommand() {
    let dialog = AgentDrawnDialog(.shownCommand("printf a-b-c-\nd > /dev/null"))
    let request = permission(.shell, "printf a-b-c-d > /dev/null")
    #expect(dialog.matches(request))
    #expect(!dialog.matches(permission(.shell, "printf a-b-c-d > /dev/nul")))
    #expect(dialog.quotesWhole)
  }

  @Test("A patch is every path it writes to, its relative ones against its working directory")
  func patch() {
    let dialog = AgentDrawnDialog(.patch(["/proj/notes.txt", "/proj/App/Mo\ndel.swift"]))
    #expect(dialog.matches(permission(.patch, "notes.txt\nApp/Model.swift", in: "/proj")))
    #expect(dialog.matches(permission(.patch, "/proj/notes.txt\n./App/Model.swift", in: "/proj")))
    // One file more, or less, is another patch.
    #expect(!dialog.matches(permission(.patch, "notes.txt", in: "/proj")))
    #expect(!dialog.matches(permission(.patch, "notes.txt\nApp/Model.swift\nb", in: "/proj")))
    #expect(!dialog.matches(permission(.patch, "notes.txt\nApp/Model.swift", in: "/other")))
  }

  @Test("On Windows, a patch's paths are the same written with either separator (#886)")
  func windowsPatch() {
    let folder = #"C:\Users\a\vibe project"#
    let dialog = AgentDrawnDialog(
      .patch([folder + #"\notes.txt"#, "C:\\Users\\a\\vibe\nproject\\App\\Model.swift"]))
    #expect(dialog.matches(permission(.patch, "notes.txt\nApp/Model.swift", in: folder)))
    #expect(dialog.matches(permission(.patch, "x/../notes.txt\n.\\App\\Model.swift", in: folder)))
    #expect(
      dialog.matches(
        permission(.patch, "C:/Users/a/vibe project/notes.txt\nApp/Model.swift", in: folder)))
    // One file more, or less, or another folder's, is another patch.
    #expect(!dialog.matches(permission(.patch, "notes.txt", in: folder)))
    #expect(!dialog.matches(permission(.patch, "notes.txt\nApp/Model.swift\nb", in: folder)))
    #expect(!dialog.matches(permission(.patch, "notes.txt\nApp/Model.swift", in: #"C:\other"#)))
    #expect(!dialog.matches(permission(.patch, "../notes.txt\nApp/Model.swift", in: folder)))
    let share = AgentDrawnDialog(.patch([#"\\server\proj\notes.txt"#]))
    #expect(share.matches(permission(.patch, "notes.txt", in: #"\\server\proj"#)))
    // The file Codex's notification names.
    let file = AgentDrawnDialog(.file(#"App\Model.swift"#))
    #expect(file.matches(permission(.patch, "App/Model.swift", in: folder)))
    #expect(!file.matches(permission(.patch, "App/SubModel.swift", in: folder)))
    #if !os(Windows)
      // Elsewhere, the character is one of the name's.
      let name = AgentDrawnDialog(.patch([#"/proj/a\b"#]))
      #expect(name.matches(permission(.patch, #"a\b"#, in: "/proj")))
      #expect(!name.matches(permission(.patch, "a/b", in: "/proj")))
    #endif
  }

  @Test("Within a line, a command is read blank for blank")
  func blanksWithinALine() {
    let dialog = AgentDrawnDialog(.shownCommand("rm -rf / tmp/x"))
    #expect(!dialog.matches(permission(.shell, "rm -rf /tmp/x")))
    #expect(dialog.matches(permission(.shell, "rm -rf / tmp/x")))
    // A command's own lines, their indent taken off by the dialog.
    let heredoc = AgentDrawnDialog(.shownCommand("cat <<EOF\nindented\nEOF"))
    #expect(heredoc.matches(permission(.shell, "cat <<EOF\n    indented\nEOF")))
  }

  @Test("A host is the target of a network access, whose dialog shows no command")
  func host() {
    let host = AgentDrawnDialog(.host("example.org"))
    let access = AgentRequest(
      id: AgentRequestID(sessionID: SessionID(), key: "n"), receivedAt: t1, kind: .approval,
      content: .permission(
        AgentToolPermission(
          tool: .shell, toolName: "Bash", subject: "curl x",
          purpose: "network-access https://example.org:443")),
      reference: AgentToolReference(tool: "Bash"), isShown: false)
    #expect(host.matches(access))
    #expect(!AgentDrawnDialog(.host("example.com")).matches(access))
    #expect(!host.matches(permission(.shell, "curl x")))
    // The command's dialog is not the access's, though its command is the same.
    #expect(!AgentDrawnDialog(.shownCommand("curl x")).matches(access))
    #expect(AgentDrawnDialog.host(of: "[::1]:8080") == "::1")
    #expect(!AgentDrawnDialog(.host("::1")).matches(access))
  }

  // MARK: - Answering

  @Test(
    "Two commands that start alike: the first is offered, and answered once the screen shows it")
  func sameStartAnsweredOnScreen() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("touch alpha")
    _ = await fixture.ask("touch alpine")
    await fixture.tracker.terminalNotification(fixture.id, "start:touch alp")
    #expect(await fixture.answering(first) == .fromPalette([.allowOnce, .deny]))

    await fixture.screen.show("Would you like to run the following command?\n$ touch alpha")
    #expect(await fixture.answer(.allowOnce, to: first) == .sent)
    #expect(await fixture.written.bytes == [[0x79]])
  }

  @Test("The screen shows the other command: nothing is typed, and that one's card takes over")
  func sameStartOtherOnScreen() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("touch alpha")
    let second = await fixture.ask("touch alpine")
    await fixture.tracker.terminalNotification(fixture.id, "start:touch alp")

    await fixture.screen.show("$ touch alpine")
    #expect(await fixture.answer(.allowOnce, to: first) == .requestGone)
    #expect(await fixture.written.bytes.isEmpty)
    // Drawn after the first and never drawn itself, the first was settled by Codex's review.
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [second])
    #expect(await fixture.answering(second) == .fromPalette([.allowOnce, .deny]))
    #expect(await fixture.answer(.allowOnce, to: second) == .sent)
    #expect(await fixture.written.bytes == [[0x79]])
  }

  @Test(
    "A screen that shows no dialog, or one cut short, gets nothing typed",
    arguments: [
      nil, "› Ask Codex to do anything", "[… 9 lines] ctrl+a view all",
    ])
  func unreadable(_ text: String?) async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("touch alpha")
    _ = await fixture.ask("touch alpine")
    await fixture.tracker.terminalNotification(fixture.id, "start:touch alp")

    await fixture.screen.show(text)
    #expect(await fixture.answer(.allowOnce, to: first) == .otherDialog)
    #expect(await fixture.answer(.deny, to: first) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test(
    "A dialog its terminal cuts short is answered in a taller one, then given back its size (#915)",
    arguments: ["touch alpha", "rm alpha"])
  func cutDialog(_ drawn: String) async {
    // Drawn whole, it may prove to be another command's: nothing is typed then either.
    let expected: AnswerAgentRequest.Outcome = drawn == "touch alpha" ? .sent : .otherDialog
    let fixture = Fixture()
    await fixture.start()
    let request = await fixture.ask("touch alpha")
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch alpha")
    await fixture.screen.show("cut: 37")
    let rows = Heights()
    let (screen, written) = (fixture.screen, fixture.written)
    let answer = AnswerAgentRequest(
      tracker: fixture.tracker,
      write: { _, bytes in
        // Never typed into the terminal that shows only a part.
        #expect(await rows.asked.count == 1)
        #expect(await rows.restored == 0)
        await written.append(bytes)
        return true
      },
      screen: { _ in await screen.text },
      enlarge: { _, count in
        await rows.ask(count)
        await screen.show("$ \(drawn)")
        return true
      },
      restore: { _ in await rows.restore() },
      sleep: { _ in await Task.yield() })
    #expect(await answer(.allowOnce, to: request) == expected)
    #expect(await written.bytes == (expected == .sent ? [[0x79]] : []))
    #expect(await rows.asked == [104])
    #expect(await rows.restored == 1)
  }

  @Test("Still cut short in a taller terminal, or too tall for any: nothing is typed (#915)")
  func cutForGood() async {
    for (lines, enlarged) in [(37, 1), (5_000, 0)] {
      let fixture = Fixture()
      await fixture.start()
      let request = await fixture.ask("touch alpha")
      await fixture.tracker.terminalNotification(fixture.id, "whole:touch alpha")
      await fixture.screen.show("cut: \(lines)")
      let rows = Heights()
      let (screen, written) = (fixture.screen, fixture.written)
      let answer = AnswerAgentRequest(
        tracker: fixture.tracker,
        write: { _, bytes in
          await written.append(bytes)
          return true
        },
        screen: { _ in await screen.text },
        enlarge: { _, count in
          await rows.ask(count)
          return true
        },
        restore: { _ in await rows.restore() },
        sleep: { _ in await Task.yield() })
      #expect(await answer(.allowOnce, to: request) == .otherDialog)
      #expect(await written.bytes.isEmpty)
      #expect(await rows.asked.count == enlarged)
      #expect(await rows.restored == enlarged)
      #expect(
        await fixture.tracker.dialogSeen("cut: \(lines)", insteadOf: request) == .cutShort)
    }
  }

  @Test("A command without the tabs of another waiting: the dialog may be either's (#915)")
  func tabsOfAnother() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("echo a\tb")
    _ = await fixture.ask("echo ab")
    await fixture.tracker.terminalNotification(fixture.id, "start:echo a")
    await fixture.screen.show("$ echo ab")
    #expect(await fixture.answer(.allowOnce, to: first) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
    #expect(
      await fixture.tracker.dialogSeen("$ echo ab", insteadOf: first) == .severalRequests)
    #expect(await fixture.tracker.dialogSeen("$ ls", insteadOf: first) == .unknownRequest)
    #expect(await fixture.tracker.dialogSeen(nil, insteadOf: first) == .noScreen)
  }

  @Test("Tabs left out by the dialog of a command alone: it is answered (#915)")
  func tabsAlone() async {
    let fixture = Fixture()
    await fixture.start()
    let request = await fixture.ask("echo a\tb")
    await fixture.tracker.terminalNotification(fixture.id, "start:echo a")
    await fixture.screen.show("$ echo ab")
    #expect(await fixture.answer(.allowOnce, to: request) == .sent)
  }

  @Test("Tabs left out, a command that reads the same settled earlier: nothing is typed (#915)")
  func tabsOfOneSettled() async {
    let fixture = Fixture()
    await fixture.start()
    let settled = await fixture.ask("echo ab")
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(await eventually(fixture.tracker, fixture.id) { $0?.requests.isEmpty == true })
    let request = await fixture.ask("echo a\tb")
    #expect(request != settled)
    await fixture.tracker.terminalNotification(fixture.id, "start:echo a")
    await fixture.screen.show("$ echo ab")
    #expect(await fixture.answer(.allowOnce, to: request) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("Tabs left out, a request taken away on a guess: nothing is typed (#915)")
  func tabsTrackLost() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("echo a\tb")
    let request = await fixture.ask("echo a\tb")
    await fixture.tracker.terminalNotification(fixture.id, "start:echo a")
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(
      await eventually(fixture.tracker, fixture.id) { $0?.requests.map(\.id) == [request] })
    #expect(await fixture.tracker.state(for: fixture.id)?.isTrackLost == true)
    await fixture.screen.show("$ echo ab")
    #expect(await fixture.answer(.allowOnce, to: request) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("The command left has no tab, the one taken away on a guess has: nothing is typed (#915)")
  func tabsOfOneTakenAway() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("echo a\tb")
    let request = await fixture.ask("echo ab")
    await fixture.tracker.terminalNotification(fixture.id, "start:echo a")
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(
      await eventually(fixture.tracker, fixture.id) { $0?.requests.map(\.id) == [request] })
    await fixture.screen.show("$ echo ab")
    #expect(await fixture.answer(.allowOnce, to: request) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("A command drawn otherwise, a space where the other has a tab, is no doubt (#915)")
  func spaceIsNoTab() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("then echo a")
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(await eventually(fixture.tracker, fixture.id) { $0?.requests.isEmpty == true })
    let request = await fixture.ask("then\techo a")
    await fixture.tracker.terminalNotification(fixture.id, "start:then")
    await fixture.screen.show("$ thenecho a")
    #expect(await fixture.answer(.allowOnce, to: request) == .sent)
  }

  @Test("A command settled earlier, only its line ends apart, is no doubt (#915)")
  func laidOutOtherwise() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("echo a\n")
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(await eventually(fixture.tracker, fixture.id) { $0?.requests.isEmpty == true })
    let request = await fixture.ask("echo a")
    await fixture.tracker.terminalNotification(fixture.id, "whole:echo a")
    await fixture.screen.show("$ echo a")
    #expect(await fixture.answer(.allowOnce, to: request) == .sent)
  }

  @Test("A script tried again with another indent, the first one settled, is answered (#915)")
  func indentedAgain() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("if x:\nrun")
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(await eventually(fixture.tracker, fixture.id) { $0?.requests.isEmpty == true })
    let request = await fixture.ask("if x:\n  run")
    await fixture.tracker.terminalNotification(fixture.id, "whole:if x:\n  run")
    await fixture.screen.show("$ if x:\n> run")
    #expect(await fixture.answer(.allowOnce, to: request) == .sent)
  }

  @Test("The same two scripts, the first taken away on a guess: nothing is typed (#915)")
  func indentedTrackLost() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("if x:\nrun")
    let request = await fixture.ask("if x:\n  run")
    await fixture.tracker.terminalNotification(fixture.id, "start:if x:")
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(
      await eventually(fixture.tracker, fixture.id) { $0?.requests.map(\.id) == [request] })
    await fixture.screen.show("$ if x:\n> run")
    #expect(await fixture.answer(.allowOnce, to: request) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("The dialog leaves its place to another between any two readings: nothing is typed (#915)")
  func changedBeforeTheKey() async {
    // Never changed, then from each reading on: the last one is right before the key.
    var readings = Int.max
    var changesAfter = Int.max
    repeat {
      let fixture = Fixture()
      await fixture.start()
      let request = await fixture.ask("touch alpha")
      await fixture.tracker.terminalNotification(fixture.id, "whole:touch alpha")
      let (count, written, limit) = (Count(), fixture.written, changesAfter)
      let answer = AnswerAgentRequest(
        tracker: fixture.tracker,
        write: { _, bytes in
          await written.append(bytes)
          return true
        },
        screen: { _ in
          await count.add()
          return await count.value <= limit ? "$ touch alpha" : "$ touch beta"
        },
        sleep: { _ in await Task.yield() })
      let outcome = await answer(.allowOnce, to: request)
      if changesAfter == Int.max {
        #expect(outcome == .sent)
        readings = await count.value
        #expect(readings >= 3)
        changesAfter = 0
      } else {
        #expect(outcome == .otherDialog, "after \(changesAfter) readings")
        #expect(await written.bytes.isEmpty, "after \(changesAfter) readings")
      }
      changesAfter += 1
    } while changesAfter < readings
  }

  @Test("A request the dialog drawn cannot be stays answered in the session")
  func notACandidate() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("ls")
    _ = await fixture.ask("touch alpha")
    _ = await fixture.ask("touch alpine")
    await fixture.tracker.terminalNotification(fixture.id, "start:touch alp")
    #expect(await fixture.answering(first) == .inTerminalOnly(.uncertain))
  }

  @Test("The same command twice, the second's report read after its dialog: nothing is typed")
  func sameCommandReportedLate() async {
    let fixture = Fixture()
    await fixture.start()
    // A is settled by Codex's review, with no dialog; B, the very same command, is drawn. Its
    // report was written before its dialog, but is not read yet when the notification is.
    let first = await fixture.ask("rm -rf build")
    await fixture.logs.writeUnread("ask", at: t1, for: fixture.id, payload: "rm -rf build")
    await fixture.tracker.terminalNotification(fixture.id, "whole:rm -rf build")
    #expect(await fixture.answering(first) == .fromPalette([.allowOnce, .deny]))

    await fixture.screen.show("$ rm -rf build")
    let answer = Task { await fixture.answer(.allowOnce, to: first) }
    await fixture.endAsked()
    await fixture.logs.read(fixture.id)
    #expect(await answer.value == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("Catching up waits until the log is read to its end, not for a while")
  func catchUpWaitsForTheLine() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("ls")
    await fixture.logs.writeUnread("ask", at: t1, for: fixture.id, payload: "touch a")
    let tracker = fixture.tracker
    let id = fixture.id
    let caughtUp = Task {
      let reached = await tracker.catchUp(id)
      return (reached, await tracker.state(for: id)?.requests.count)
    }
    // The line is read only once the end of the log is known: had the wait not waited, the
    // request would not be there yet.
    await fixture.endAsked()
    await fixture.logs.read(fixture.id)
    let (reached, count) = await caughtUp.value
    #expect(reached)
    #expect(count == 2)
  }

  @Test("A log that is not read in time gets nothing typed")
  func catchUpLimit() async {
    let fixture = Fixture(sleep: { duration in
      // Only the wait for the log ends; nothing else the tracker times does.
      guard duration != TrackAgentActivity.catchUpLimit else { return }
      try await Task.sleep(for: .seconds(3600))
    })
    await fixture.start()
    let first = await fixture.ask("touch alpha")
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch alpha")
    await fixture.logs.writeUnread("ask", at: t1, for: fixture.id, payload: "touch b")

    await fixture.screen.show("$ touch alpha")
    #expect(await fixture.answer(.allowOnce, to: first) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("A command quoted whole and alone on screen is answered as before")
  func wholeAndAlone() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("touch alpha")
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch alpha")
    await fixture.screen.show("$ touch alpha")
    #expect(await fixture.answer(.allowOnce, to: first) == .sent)
  }

  @Test("An MCP tool's form names its tool: alone in the queue, its request is answered")
  func mcpTool() async {
    let fixture = Fixture()
    await fixture.start()
    let tool = await fixture.ask("", event: "mcp")
    await fixture.tracker.terminalNotification(fixture.id, "server:echo-box")
    #expect(await fixture.answering(tool) == .fromPalette([.allowOnce, .deny]))

    // Another tool of the same server is not it.
    await fixture.screen.show("tool: echo-box read_note")
    #expect(await fixture.answer(.allowOnce, to: tool) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)

    await fixture.screen.show("tool: echo-box write_note")
    #expect(await fixture.answer(.allowOnce, to: tool) == .sent)
    #expect(await fixture.written.bytes == [[0x79]])
  }

  @Test("Of three commands asked at once, the last is drawn after the first: its card comes (#915)")
  func lastAskedDrawnFirst() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("touch a")
    let second = await fixture.ask("touch b")
    let third = await fixture.ask("touch c")
    // Codex says each as it comes, the first one's dialog on screen all along.
    for command in ["touch a", "touch b", "touch c"] {
      await fixture.tracker.terminalNotification(fixture.id, "whole:\(command)")
    }
    #expect(await fixture.answering(first) == .inTerminalOnly(.uncertain))
    await fixture.screen.show("$ touch a")
    // The first is the one drawn: said so once, and answered from its card.
    #expect(await fixture.answer.nameDialog(in: fixture.id))
    #expect(await !fixture.answer.nameDialog(in: fixture.id))
    #expect(await fixture.answer(.allowOnce, to: first) == .sent)
    // Two wait: which one is drawn is not known until the screen is read.
    #expect(await fixture.answering(second) == .inTerminalOnly(.uncertain))
    await fixture.screen.show("$ touch c")
    #expect(await fixture.answer.nameDialog(in: fixture.id))
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [third, second])
    #expect(await fixture.answering(third) == .fromPalette([.allowOnce, .deny]))
    #expect(await fixture.answer(.allowOnce, to: third) == .sent)
    await fixture.screen.show("$ touch b")
    #expect(await fixture.answer(.allowOnce, to: second) == .sent)
    #expect(await fixture.written.bytes.count == 3)
  }

  @Test(
    "Three long commands, quoted in part: after the first, the next is read off the screen (#915)",
    arguments: [true, false])
  func longCommandsAtOnce(isNamedAhead: Bool) async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("touch alpha")
    let second = await fixture.ask("touch alpine")
    let third = await fixture.ask("touch alps")
    for _ in 0..<3 { await fixture.tracker.terminalNotification(fixture.id, "start:touch alp") }
    await fixture.screen.show("$ touch alpha")
    // Named by the watch, or by the answer itself.
    if isNamedAhead { #expect(await fixture.answer.nameDialog(in: fixture.id)) }
    #expect(await fixture.answer(.allowOnce, to: first) == .sent)
    #expect(await fixture.answering(second) == .inTerminalOnly(.uncertain))
    await fixture.screen.show("$ touch alps")
    #expect(await fixture.answer.nameDialog(in: fixture.id))
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [third, second])
  }

  @Test("The dialog is named before anyone answers, never while an answer is typed (#915)")
  func namedAhead() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("touch a")
    let second = await fixture.ask("touch b")
    for command in ["touch a", "touch b"] {
      await fixture.tracker.terminalNotification(fixture.id, "whole:\(command)")
    }
    await fixture.screen.show("$ touch b")
    #expect(await !fixture.answer.nameDialog(in: fixture.id) { true })
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [first, second])
    #expect(await fixture.answer.nameDialog(in: fixture.id))
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [second, first])
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("A command set aside while its review went on comes back with its dialog (#915)")
  func reviewedLate() async {
    let fixture = Fixture()
    await fixture.start()
    let late = await fixture.ask("touch a")
    let drawn = await fixture.ask("touch b")
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch b")
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [drawn])
    await fixture.screen.show("$ touch b")
    #expect(await fixture.answer(.allowOnce, to: drawn) == .sent)
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.isEmpty == true)
    // Another command's dialog brings nothing back.
    await fixture.screen.show("$ touch z")
    #expect(await !fixture.answer.nameDialog(in: fixture.id))
    await fixture.screen.show("$ touch a")
    #expect(await fixture.answer.nameDialog(in: fixture.id))
    #expect(await fixture.answering(late) == .fromPalette([.allowOnce, .deny]))
    #expect(await fixture.answer(.allowOnce, to: late) == .sent)
    #expect(await fixture.written.bytes.count == 2)
  }

  @Test("Answered in the terminal, a command does not come back over the screen it left (#915)")
  func answeredInTheTerminal() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("touch a")
    let second = await fixture.ask("touch b")
    for command in ["touch a", "touch b"] {
      await fixture.tracker.terminalNotification(fixture.id, "whole:\(command)")
    }
    // Answered before the screen was read: taken away on a guess, its dialog not redrawn yet.
    await fixture.tracker.userInput(fixture.id, [0x79])
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [second])
    for text in ["$ touch a", "", "cut: 37", "$ touch a"] {
      await fixture.screen.show(text)
      #expect(await !fixture.answer.nameDialog(in: fixture.id), "\(text)")
      #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [second])
    }
    // The next one drawn, the first may be asked after all.
    await fixture.screen.show("$ touch b")
    #expect(await fixture.answer.nameDialog(in: fixture.id))
    #expect(await fixture.answer(.allowOnce, to: second) == .sent)
    await fixture.screen.show("$ touch a")
    #expect(await fixture.answer.nameDialog(in: fixture.id))
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [first])
  }

  @Test("A patch like one set aside, no word of its dialog, is shown to be answered there (#915)")
  func hiddenLikeOneSetAside() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("a.txt", event: "patch")
    let command = await fixture.ask("touch b")
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch b")
    await fixture.screen.show("$ touch b")
    #expect(await fixture.answer(.allowOnce, to: command) == .sent)
    let patch = await fixture.ask("a.txt", event: "patch")
    let shown = "Destination: /p/a.txt\n› 1. Yes, proceed (y)\n  2. No (esc)"
    #expect(await !fixture.tracker.dialogOnScreen(shown, readBefore: shown, isFor: patch))
    #expect(await fixture.tracker.dialogUnnamedOnScreen(shown, readBefore: shown, isFor: patch))
    #expect(
      await fixture.tracker.state(for: fixture.id)?.drawnCandidates.contains(patch) == true)
    #expect(await fixture.tracker.dialogSeen(shown, insteadOf: patch) == .severalRequests)
  }

  @Test("A request set aside as the application closes leaves a doubt for the next launch (#915)")
  func setAsideThenRelaunched() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("a.txt", event: "patch")
    _ = await fixture.ask("touch b")
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch b")
    #expect(await fixture.tracker.state(for: fixture.id)?.isFirstRequestUncertain == false)
    await fixture.tracker.flush()
    #expect(await fixture.store.stored[fixture.id]?.isFirstRequestUncertain == true)
  }

  @Test("A patch set aside does not come back: its files may be another's (#915)")
  func patchSetAside() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("a.txt", event: "patch")
    _ = await fixture.ask("touch b")
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch b")
    await fixture.screen.show("Destination: /p/a.txt")
    #expect(await !fixture.answer.nameDialog(in: fixture.id))
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.count == 1)
  }

  @Test("A patch of the same files as one set aside is answered in the terminal (#915)")
  func patchLikeOneSetAside() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("a.txt", event: "patch")
    let command = await fixture.ask("touch b")
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch b")
    await fixture.screen.show("$ touch b")
    #expect(await fixture.answer(.allowOnce, to: command) == .sent)
    let patch = await fixture.ask("a.txt", event: "patch")
    await fixture.tracker.terminalNotification(fixture.id, "file:a.txt")
    await fixture.screen.show("Destination: /p/a.txt")
    #expect(await fixture.answer(.allowOnce, to: patch) == .otherDialog)
    #expect(await fixture.written.bytes.count == 1)
  }

  @Test("A dialog that fits a command set aside too is answered in the terminal (#915)")
  func fitsOneSetAside() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("if x:\nrun")
    let request = await fixture.ask("if x:\n  run")
    await fixture.tracker.terminalNotification(fixture.id, "whole:if x:\n  run")
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [request])
    await fixture.screen.show("$ if x:\n> run")
    #expect(await fixture.answer(.allowOnce, to: request) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("Two calls of the same MCP tool read the same: neither is answered from outside")
  func sameMCPToolTwice() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("", event: "mcp")
    _ = await fixture.ask("", event: "mcp")
    await fixture.tracker.terminalNotification(fixture.id, "server:echo-box")
    await fixture.screen.show("tool: echo-box write_note")
    #expect(await fixture.answer(.allowOnce, to: first) == .otherDialog)
    #expect(await fixture.answer(.deny, to: first) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("A dialog that changed while the log was read gets nothing typed")
  func changedWhileCatchingUp() async {
    let fixture = Fixture()
    await fixture.start()
    let first = await fixture.ask("touch alpha")
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch alpha")
    await fixture.screen.show("$ touch alpha")
    await fixture.logs.writeUnread("ask", at: t1, for: fixture.id, payload: "touch beta")
    let answer = Task { await fixture.answer(.allowOnce, to: first) }
    await fixture.endAsked()
    // Another dialog is drawn meanwhile, its report written after the end the answer waits for.
    await fixture.screen.show("$ touch gamma")
    await fixture.logs.read(fixture.id)
    #expect(await answer.value == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("Two patches of the same files, not drawn yet, are two requests")
  func samePatchTwice() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("a.txt", event: "patch")
    _ = await fixture.ask("a.txt", event: "patch")
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.count == 2)
  }

  @Test("A request taken away on a guess: a patch drawn may be its, a command reads the same")
  func trackLost() async {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("a.txt", event: "patch")
    let patch = await fixture.ask("a.txt", event: "patch")
    await fixture.tracker.terminalNotification(fixture.id, "file:a.txt")
    // A tool ran: the first is taken as the one, which it may not have been.
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(await eventually(fixture.tracker, fixture.id) { $0?.requests.map(\.id) == [patch] })
    #expect(await fixture.answering(patch) == .fromPalette([.allowOnce, .deny]))
    // The patch on screen may be the one taken away, whose changes are not this one's.
    await fixture.screen.show("Destination: /p/a.txt")
    #expect(await fixture.answer(.allowOnce, to: patch) == .otherDialog)
    #expect(await fixture.written.bytes.isEmpty)

    let other = Fixture()
    await other.start()
    _ = await other.ask("touch a")
    let command = await other.ask("touch a")
    await other.tracker.terminalNotification(other.id, "whole:touch a")
    await other.logs.write("done", at: t1, for: other.id)
    #expect(await eventually(other.tracker, other.id) { $0?.requests.map(\.id) == [command] })
    await other.screen.show("$ touch a")
    #expect(await other.answer(.allowOnce, to: command) == .sent)
  }

  // MARK: - A dialog no hook reports (#603)

  @Test(
    "A command settled with no dialog is not taken for a dialog no hook reports, which is answered")
  func unreportedOverStalePermission() async throws {
    let fixture = Fixture()
    await fixture.start()
    // Reported, then settled by Codex's review with no dialog and no word of it.
    let command = await fixture.ask("./gradlew :shared:desktopTest")
    await fixture.screen.show("Working…")
    let following = Task { await fixture.answer.followPermissionDialog(command) }
    // Half an hour later, Computer Use asks: announced by its server, reported by no hook.
    await fixture.tracker.terminalNotification(fixture.id, "form:cua")
    await fixture.screen.show("computer: J-Method\n› 1. Allow")
    await following.value
    let state = try #require(await fixture.tracker.state(for: fixture.id))
    // First, the dialog on screen; the command kept behind it, hidden, for it may still draw one.
    #expect(state.requests.count == 2)
    let request = try #require(state.requests.first)
    #expect(request.isShown)
    #expect(request.screenReading == .unreportedDialog)
    #expect(!state.isFirstRequestUncertain)
    #expect(state.requests.last?.id == command)
    #expect(state.requests.last?.isShown == false)
    #expect(
      request.content
        == .permission(
          AgentToolPermission(
            tool: .mcp(server: "cua", tool: "js"), toolName: "js", subject: "J-Method")))
    #expect(await fixture.answering(request.id) == .fromPalette([.allowOnce, .deny]))
    #expect(await fixture.answer(.allowOnce, to: request.id) == .sent)
    #expect(await fixture.written.bytes == [[0x79]])
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [command])
  }

  @Test("A command still under review when a dialog no hook reports is drawn draws its own after")
  func unreportedBeforeReviewedCommand() async throws {
    let fixture = Fixture()
    await fixture.start()
    let command = await fixture.ask("touch a")
    let shown = "computer: J-Method"
    #expect(
      await fixture.tracker.dialogUnreportedOnScreen(shown, readBefore: shown, in: fixture.id))
    let card = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    await fixture.screen.show(shown)
    #expect(await fixture.answer(.allowOnce, to: card.id) == .sent)
    // The review over, Codex draws the command's dialog: its card answers it.
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [command])
    await fixture.tracker.terminalNotification(fixture.id, "whole:touch a")
    await fixture.screen.show("$ touch a")
    #expect(await fixture.answer(.allowOnce, to: command) == .sent)
    #expect(await fixture.written.bytes == [[0x79], [0x79]])
  }

  @Test("A dialog no hook reports, answered in the terminal, takes its card away as it goes")
  func unreportedGone() async throws {
    let fixture = Fixture()
    await fixture.start()
    let shown = "computer: J-Method\n› 1. Allow"
    #expect(
      await fixture.tracker.dialogUnreportedOnScreen(shown, readBefore: shown, in: fixture.id))
    let card = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    // Still drawn, or blank as it is redrawn: the card stays.
    #expect(await !fixture.tracker.unreportedDialogGone(shown, readBefore: shown, isFor: card.id))
    #expect(await !fixture.tracker.unreportedDialogGone("", readBefore: "Working…", isFor: card.id))
    #expect(
      await !fixture.tracker.unreportedDialogGone("Working…", readBefore: shown, isFor: card.id))
    await fixture.screen.show(shown)
    let following = Task { await fixture.answer.followPermissionDialog(card.id) }
    // `2` typed in the terminal: Computer Use goes on with the app, its tool still running.
    await fixture.screen.show("• Using computer · 1 action")
    await following.value
    let state = try #require(await fixture.tracker.state(for: fixture.id))
    #expect(state.requests.isEmpty)
    #expect(state.activity == .working)
    #expect(await fixture.written.bytes.isEmpty)
  }

  @Test("Its track lost, a queue still answers a dialog no hook reports, which names its app whole")
  func unreportedTrackLost() async throws {
    let fixture = Fixture()
    await fixture.start()
    _ = await fixture.ask("a.txt", event: "patch")
    _ = await fixture.ask("a.txt", event: "patch")
    await fixture.tracker.terminalNotification(fixture.id, "file:a.txt")
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(await eventually(fixture.tracker, fixture.id) { $0?.isTrackLost == true })
    let shown = "computer: J-Method"
    #expect(
      await fixture.tracker.dialogUnreportedOnScreen(shown, readBefore: shown, in: fixture.id))
    let card = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    await fixture.screen.show(shown)
    #expect(await fixture.answer(.allowOnce, to: card.id) == .sent)
  }

  @Test("A form only announced, and unread as a dialog no hook reports, is read for a while only")
  func announcedFormReadForAWhile() async throws {
    let fixture = Fixture()
    await fixture.start()
    await fixture.tracker.terminalNotification(fixture.id, "form:echo")
    let form = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    await fixture.screen.show("Field 1/2\n› 1. Yes")
    await fixture.answer.followPermissionDialog(form.id)
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [form.id])
  }

  @Test("A form only announced is read: the dialog no hook reports takes its place")
  func unreportedOverAnnouncedForm() async throws {
    let fixture = Fixture()
    await fixture.start()
    await fixture.tracker.terminalNotification(fixture.id, "form:cua")
    let form = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    #expect(form.awaitsScreenReading)
    // Some other form: still answered in the terminal, and read again.
    await fixture.screen.show("Field 1/2\n› 1. Yes")
    let following = Task { await fixture.answer.followPermissionDialog(form.id) }
    await fixture.screen.show("computer: J-Method\n› 1. Allow")
    await following.value
    let state = try #require(await fixture.tracker.state(for: fixture.id))
    #expect(state.requests.count == 1)
    let request = try #require(state.requests.first)
    #expect(request.id != form.id)
    #expect(await fixture.answering(request.id) == .fromPalette([.allowOnce, .deny]))
    // Read again, the same dialog is the request already queued.
    await fixture.tracker.dialogUnreportedOnScreen(
      "computer: J-Method", readBefore: "computer: J-Method", in: fixture.id)
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.map(\.id) == [request.id])
  }

  @Test("A permission only announced is read: the dialog drawn takes its place, then is answered")
  func unreportedOverAnnouncedPermission() async throws {
    let fixture = Fixture()
    await fixture.start()
    await fixture.tracker.terminalNotification(fixture.id, "permission")
    let announced = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    #expect(announced.screenReading == .announcedForm)
    // Not drawn yet, then drawn: its card is the screen's.
    await fixture.screen.show("Working…")
    let following = Task { await fixture.answer.followPermissionDialog(announced.id) }
    await fixture.screen.show("computer: J-Method")
    await following.value
    let state = try #require(await fixture.tracker.state(for: fixture.id))
    #expect(state.requests.count == 1)
    let request = try #require(state.requests.first)
    #expect(request.id.isReadOffScreen)
    #expect(await fixture.answering(request.id) == .fromPalette([.allowOnce, .deny]))
    #expect(await fixture.answer(.allowOnce, to: request.id) == .sent)
    #expect(await fixture.written.bytes == [[0x79]])
    // The review over, the status line says so: nothing else is settled.
    await fixture.logs.write("done", at: t1, for: fixture.id)
    #expect(await eventually(fixture.tracker, fixture.id) { $0?.activity == .working })
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.isEmpty == true)
  }

  @Test("Its card left behind, another app asked: nothing is typed, and the new card takes over")
  func unreportedOtherApp() async throws {
    let fixture = Fixture()
    await fixture.start()
    let shown = "computer: J-Method"
    #expect(
      await fixture.tracker.dialogUnreportedOnScreen(shown, readBefore: shown, in: fixture.id))
    let old = try #require(await fixture.tracker.state(for: fixture.id)?.requests.first)
    // Answered in the terminal by its digit, which settles nothing: the same call asks again.
    await fixture.screen.show("computer: Notes")
    // Gone, as the palette says: the new card is there to answer, not the terminal.
    #expect(await fixture.answer(.allowOnce, to: old.id) == .requestGone)
    #expect(await fixture.written.bytes.isEmpty)
    let state = try #require(await fixture.tracker.state(for: fixture.id))
    #expect(state.requests.count == 1)
    let notes = try #require(state.requests.first)
    #expect(notes.id != old.id)
    guard case .permission(let permission) = notes.content else {
      Issue.record("Not a permission: \(notes.content)")
      return
    }
    #expect(permission.subject == "Notes")
    #expect(await fixture.answer(.allowOnce, to: notes.id) == .sent)
    #expect(await fixture.written.bytes == [[0x79]])
  }

  @Test("A dialog no hook reports is made a request of only once drawn on both readings")
  func unreportedFlashing() async {
    let fixture = Fixture()
    await fixture.start()
    #expect(
      await !fixture.tracker.dialogUnreportedOnScreen(
        "computer: J-Method", readBefore: "Working…", in: fixture.id))
    #expect(
      await !fixture.tracker.dialogUnreportedOnScreen(
        "computer: J-Method", readBefore: "computer: Finder", in: fixture.id))
    #expect(await fixture.tracker.state(for: fixture.id)?.requests.isEmpty == true)
  }

  // MARK: -

  private func permission(
    _ tool: AgentToolPermission.Tool, _ subject: String?, in directory: String? = nil
  ) -> AgentRequest {
    AgentRequest(
      id: AgentRequestID(sessionID: SessionID(), key: "r"), receivedAt: t1, kind: .approval,
      content: .permission(
        AgentToolPermission(
          tool: tool, toolName: "t", subject: subject, workingDirectory: directory)),
      reference: AgentToolReference(tool: "t"), isShown: false)
  }
}
