import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeAgents

/// Approval dialogs as codex-cli 0.159.2 drew them in a pty 100 columns wide (#283), replayed by
/// `TerminalText.screen` as the application reads them before typing an answer, paths replaced.
/// The command was run outside the sandbox, Codex asking to: `-a on-request -s read-only`.
enum CodexApprovalScreens {
  static let workingDirectory =
    "/Users/a/Documents/clients/acme-corporation/payments/a-rather-long-repository-name-that-wrappppps/proj"
  static let codexLongCommand = #"""
    • Running printf "%s\n" alpha-bravo-charlie-delta-echo foxtrot-golf-hotel-india-juliet kilo-lima-mi…
        + Show details


      Would you like to run the following command?

      Environment: local

      Reason: Capture the approval dialog

      $ printf "%s\n" alpha-bravo-charlie-delta-echo foxtrot-golf-hotel-india-juliet
      kilo-lima-mike-november-oscar papa-quebec-romeo-sierra-tango
      uniform-victor-whiskey-xray-yankee-zulu > /dev/null


    › 1. Yes, proceed (y)
      2. Yes, and don't ask again for commands that start with `printf "%s\n" alpha-bravo-charlie-delta-
         echo foxtrot-golf-hotel-india-juliet kilo-lima-mike-november-oscar papa-quebec-romeo-sierra-
         tango uniform-victor-whiskey-xray-yankee-zulu > /dev/null` (p)
      3. No, and tell Codex what to do differently (esc)

      Press enter to confirm or esc to cancel
    """#
  static let codexHeredoc = #"""
    • Running cat <<'EOF' > /dev/null …
        + Show details


      Would you like to run the following command?

      Environment: local

      Reason: Capture a multi-line command

      $ cat <<'EOF' > /dev/null
      first line of the heredoc
      second line of the heredoc
      EOF


    › 1. Yes, proceed (y)
      2. No, and tell Codex what to do differently (esc)

      Press enter to confirm or esc to cancel
    """#
  static let codexPatchOne = #"""
    • Edited notes.txt (+1 -0)
        2 +world
        + Show details



      Would you like to make the following edits?

      Description: Apply proposed file edits
      Destination:
      /Users/a/Documents/clients/acme-corporation/payments/a-rather-long-repository-name-that-wrappppp
      s/proj/notes.txt


    › 1. Yes, proceed (y)
      2. Yes, and don't ask again for these files (a)
      3. No, and tell Codex what to do differently (esc)

      Press enter to confirm or esc to cancel
    """#
  /// Codex under Windows, as recorded from its own pseudoconsole: 80 columns (#886).
  static let codexPatchWindows = #"""
    • Added edited.txt (+1 -0)
        1 +written by the stub model
        + Show details


      Would you like to make the following edits?

      Description: Apply proposed file edits
      Destination:
      C:\Users\runneradmin\AppData\Local\Temp\vibe-requests-nybm8shq\vibe
      project\edited.txt


    › 1. Yes, proceed (y)
      2. Yes, and don't ask again for these files (a)
      3. No, and tell Codex what to do differently (esc)

      Press enter to confirm or esc to cancel
    """#
  static let codexPatchSeveral = #"""
      Would you like to make the following edits?

      Description: Apply proposed file edits
      Destination:
      /Users/a/Documents/clients/acme-corporation/payments/a-rather-long-repository-name-that-wrappppp
      s/proj/App/Model.swift
      Destination:
      /Users/a/Documents/clients/acme-corporation/payments/a-rather-long-repository-name-that-wrappppp
      s/proj/App/Models/Model.swift
      Destination:
      /Users/a/Documents/clients/acme-corporation/payments/a-rather-long-repository-name-that-wrappppp
      s/proj/docs/guide.md
      Destination:
      /Users/a/Documents/clients/acme-corporation/payments/a-rather-long-repository-name-that-wrappppp
      s/proj/notes.txt


    › 1. Yes, proceed (y)
      2. Yes, and don't ask again for these files (a)
      3. No, and tell Codex what to do differently (esc)

      Press enter to confirm or esc to cancel
    """#
  static let codexTool = #"""
    • Calling echo-box.write_note
        + Show details






      Field 1/1
      Allow the echo-box MCP server to run tool "write_note"?

      text: hello

      › 1. Allow                   Run the tool and continue
        2. Allow for this session  Run the tool and remember this choice for this session
        3. Always allow            Run the tool and remember this choice for future tool calls
        4. Cancel                  Cancel this tool call
      enter to submit | esc to cancel
    """#
  static let codexCutShort = #"""
      Would you like to run the following command?

      Environment: local

      Reason: Capture the approval dialog

      [… 9 lines] ctrl+a view all
    › 1. Yes, proceed (y)
      2. Yes, and don't ask again for commands that start with `printf "%s\n" alpha-bravo-charlie-delta-
         echo foxtrot-golf-hotel-india-juliet kilo-lima-mike-november-oscar papa-quebec-romeo-sierra-
      Press enter to confirm or esc to cancel
    """#
  /// Codex 0.179 in a terminal of 24 rows, asked to run a script of 31 lines (#915): the end of the
  /// command is left out, whatever is tried again.
  static let codexCutScript = #"""
      Would you like to run the following command?

      Environment: local

      Reason: Do you want to allow updating the project files outside the sandbox?

      $ $ErrorActionPreference = 'Stop'
      Copy-Item -Path 'src\file1.txt' -Destination 'out\file1.txt'
      Copy-Item -Path 'src\file2.txt' -Destination 'out\file2.txt'
      Copy-Item -Path 'src\file3.txt' -Destination 'out\file3.txt'
      Copy-Item -Path 'src\file4.txt' -Destination 'out\file4.txt'
      Copy-Item -Path 'src\file5.txt' -Destination 'out\file5.txt'
      Copy-Item -Path 'src\file6.txt' -Destination 'out\file6.txt'
      Copy-Item -Path 'src\file7.txt' -Destination 'out\file7.txt'
      Copy-Item -Path 'src\file8.txt' -Destination 'out\file8.txt'
      Copy-Item -Path 'src\file9.txt' -Destination 'out\file9.txt'
      Copy-Item -Path 'src\file10.txt' -Destination 'out\file10.txt'
      Copy-Item -Path 'src\file11.txt' -Destination 'out\file11.txt'
      Copy-Item -Path 'src\file12.txt' -Destination 'out\file12.txt'
      [… 37 lines] ⌃a view all
    › 1. Yes, proceed (y)
      2. No, and tell Codex what to do differently (esc)
      Press enter to confirm or esc to cancel
    """#
  /// The same dialog, its terminal made taller.
  static let codexWholeScript = #"""
      Would you like to run the following command?

      Environment: local

      Reason: Do you want to allow updating the project files outside the sandbox?

      $ $ErrorActionPreference = 'Stop'
      Copy-Item -Path 'src\file1.txt' -Destination 'out\file1.txt'
      Copy-Item -Path 'src\file2.txt' -Destination 'out\file2.txt'
      Copy-Item -Path 'src\file3.txt' -Destination 'out\file3.txt'
      Copy-Item -Path 'src\file4.txt' -Destination 'out\file4.txt'
      Copy-Item -Path 'src\file5.txt' -Destination 'out\file5.txt'
      Copy-Item -Path 'src\file6.txt' -Destination 'out\file6.txt'
      Copy-Item -Path 'src\file7.txt' -Destination 'out\file7.txt'
      Copy-Item -Path 'src\file8.txt' -Destination 'out\file8.txt'
      Copy-Item -Path 'src\file9.txt' -Destination 'out\file9.txt'
      Copy-Item -Path 'src\file10.txt' -Destination 'out\file10.txt'
      Copy-Item -Path 'src\file11.txt' -Destination 'out\file11.txt'
      Copy-Item -Path 'src\file12.txt' -Destination 'out\file12.txt'
      Copy-Item -Path 'src\file13.txt' -Destination 'out\file13.txt'
      Copy-Item -Path 'src\file14.txt' -Destination 'out\file14.txt'
      Copy-Item -Path 'src\file15.txt' -Destination 'out\file15.txt'
      Copy-Item -Path 'src\file16.txt' -Destination 'out\file16.txt'
      Copy-Item -Path 'src\file17.txt' -Destination 'out\file17.txt'
      Copy-Item -Path 'src\file18.txt' -Destination 'out\file18.txt'
      Copy-Item -Path 'src\file19.txt' -Destination 'out\file19.txt'
      Copy-Item -Path 'src\file20.txt' -Destination 'out\file20.txt'
      Copy-Item -Path 'src\file21.txt' -Destination 'out\file21.txt'
      Copy-Item -Path 'src\file22.txt' -Destination 'out\file22.txt'
      Copy-Item -Path 'src\file23.txt' -Destination 'out\file23.txt'
      Copy-Item -Path 'src\file24.txt' -Destination 'out\file24.txt'
      Copy-Item -Path 'src\file25.txt' -Destination 'out\file25.txt'
      Copy-Item -Path 'src\file26.txt' -Destination 'out\file26.txt'
      Copy-Item -Path 'src\file27.txt' -Destination 'out\file27.txt'
      Copy-Item -Path 'src\file28.txt' -Destination 'out\file28.txt'
      Copy-Item -Path 'src\file29.txt' -Destination 'out\file29.txt'
      Copy-Item -Path 'src\file30.txt' -Destination 'out\file30.txt'


    › 1. Yes, proceed (y)
      2. No, and tell Codex what to do differently (esc)

      Press enter to confirm or esc to cancel
    """#
  static let script =
    (["$ErrorActionPreference = 'Stop'"]
    + (1...30).map { #"Copy-Item -Path 'src\file\#($0).txt' -Destination 'out\file\#($0).txt'"# })
    .joined(separator: "\n")
  /// A command with tabs, which Codex 0.179 draws without them: `printf 'a<tab>b'`, then
  /// `<tab>if true; then<tab>echo x; fi`.
  static let codexTabs = #"""
      Would you like to run the following command?

      Environment: local

      Reason: Do you want to allow updating the project files outside the sandbox?

      $ printf 'ab'
      if true; thenecho x; fi


    › 1. Yes, proceed (y)
      2. No, and tell Codex what to do differently (esc)

      Press enter to confirm or esc to cancel
    """#
  /// From `approval_overlay.rs` in 0.159.2, no network access being drawn in the captures: Codex
  /// asks for one only behind its managed network proxy.
  static let codexNetwork = """
      Do you want to approve network access to "example.org"?

    › 1. Yes, just this once (y)
      2. Yes, and allow this host for this conversation (a)
      3. No, and tell Codex what to do differently (esc)

      Press enter to confirm or esc to cancel
    """
}

@Suite("Codex's approval dialog, read off the screen (#283)")
struct CodexDrawnDialogReadingTests {
  @Test("A dialog taller than its terminal names no request: nothing is allowed on it (#886)")
  func tallerThanTheTerminal() throws {
    let lines = (1...40).map { "echo line-\($0)" }
    let request = AgentRequest(
      id: AgentRequestID(sessionID: SessionID(), key: "1"), receivedAt: Date(), kind: .approval,
      content: .permission(
        AgentToolPermission(
          tool: .shell, toolName: "Bash", subject: lines.joined(separator: "\n"))),
      reference: AgentToolReference(tool: "Bash"), isShown: true)
    func dialog(_ command: [String]) -> [String] {
      ["Would you like to run the following command?", "", "$ " + command.joined(separator: "\n")]
        + ["", "› 1. Yes, proceed (y)", "  2. No, and tell Codex what to do differently (esc)", ""]
        + ["Press enter to confirm or esc to cancel"]
    }
    let keymap = CodexAnswerKeymap()
    let whole = dialog(lines).joined(separator: "\n")
    #expect(try #require(keymap.drawnDialog(onScreen: whole)).matches(request))
    // A pseudoconsole never shown keeps its last 24 lines: the title and the start are gone.
    let foot = whole.split(separator: "\n", omittingEmptySubsequences: false).suffix(24)
      .joined(separator: "\n")
    #expect(foot.contains("echo line-40") && !foot.contains("echo line-1\n"))
    #expect(keymap.drawnDialog(onScreen: foot) == nil)
    // Nor does a title over only some of the command.
    for part in [Array(lines.dropFirst(5)), Array(lines.dropLast(5))] {
      let screen = dialog(part).joined(separator: "\n")
      #expect(keymap.drawnDialog(onScreen: screen)?.matches(request) != true)
    }
  }

  @Test("A dialog its terminal cuts short says how tall it is, and is read once drawn whole (#915)")
  func cutThenWhole() throws {
    let keymap = CodexAnswerKeymap()
    let asked = request(.shell, CodexApprovalScreens.script)
    #expect(dialog(CodexApprovalScreens.codexCutScript) == nil)
    #expect(keymap.linesOfCutDialog(onScreen: CodexApprovalScreens.codexCutScript) == 37)
    #expect(keymap.linesOfCutDialog(onScreen: CodexApprovalScreens.codexCutShort) == 9)
    let whole = try #require(dialog(CodexApprovalScreens.codexWholeScript))
    #expect(whole.matches(asked))
    #expect(!whole.matches(request(.shell, CodexApprovalScreens.script + "\nRemove-Item src")))
    for screen in [
      CodexApprovalScreens.codexWholeScript, CodexApprovalScreens.codexPatchOne,
      "The log says:\n[… 37 lines] left out", "› Ask Codex to do anything",
    ] {
      #expect(keymap.linesOfCutDialog(onScreen: screen) == nil)
    }
  }

  @Test("A command's tabs, which its dialog leaves out, do not make it another command (#915)")
  func tabs() throws {
    let shown = try #require(dialog(CodexApprovalScreens.codexTabs))
    #expect(shown.matches(request(.shell, "printf 'a\tb'\n\tif true; then\techo x; fi")))
    #expect(!shown.matches(request(.shell, "printf 'a b'\n\tif true; then\techo x; fi")))
    #expect(!shown.matches(request(.shell, "printf 'a\tb'\n\tif true; then\techo y; fi")))
  }

  private func dialog(_ screen: String) -> AgentDrawnDialog? {
    CodexDrawnDialogReading.dialog(onScreen: screen)
  }

  private func request(
    _ tool: AgentToolPermission.Tool, _ subject: String?, purpose: String? = nil
  ) -> AgentRequest {
    AgentRequest(
      id: AgentRequestID(sessionID: SessionID(), key: "r"), receivedAt: Date(), kind: .approval,
      content: .permission(
        AgentToolPermission(
          tool: tool, toolName: "t", subject: subject, purpose: purpose,
          workingDirectory: CodexApprovalScreens.workingDirectory)),
      reference: AgentToolReference(tool: "t"), isShown: false)
  }

  @Test("A long command, wrapped over three lines, is read whole")
  func longCommand() throws {
    let command =
      #"printf "%s\n" alpha-bravo-charlie-delta-echo foxtrot-golf-hotel-india-juliet kilo-lima-mike-november-oscar papa-quebec-romeo-sierra-tango uniform-victor-whiskey-xray-yankee-zulu > /dev/null"#
    let shown = try #require(dialog(CodexApprovalScreens.codexLongCommand))
    #expect(shown.quotesWhole)
    #expect(shown.matches(request(.shell, command)))
    // The start the history cell above it shows, cut short, is not it.
    #expect(!shown.matches(request(.shell, #"printf "%s\n" alpha-bravo-charlie-delta-echo"#)))
    #expect(!shown.matches(request(.shell, command + " 2>&1")))
  }

  @Test("A command on several lines is read with all of them")
  func heredoc() throws {
    let command = """
      cat <<'EOF' > /dev/null
      first line of the heredoc
      second line of the heredoc
      EOF
      """
    let shown = try #require(dialog(CodexApprovalScreens.codexHeredoc))
    #expect(shown.matches(request(.shell, command)))
    #expect(!shown.matches(request(.shell, "cat <<'EOF' > /dev/null")))
  }

  @Test("A short command, under the history cell that runs it")
  func shortCommand() throws {
    let shown = try #require(dialog(DialogScreens.codexCommand))
    #expect(shown.matches(request(.shell, "touch made-by-codex.txt")))
  }

  @Test("A patch is every path it writes to, a move's destination included")
  func patches() throws {
    let one = try #require(dialog(CodexApprovalScreens.codexPatchOne))
    #expect(one.matches(request(.patch, "notes.txt")))
    #expect(!one.matches(request(.patch, "notes.txt\ndocs/guide.md")))
    let several = try #require(dialog(CodexApprovalScreens.codexPatchSeveral))
    let files = "notes.txt\ndocs/guide.md\nApp/Model.swift\nApp/Models/Model.swift"
    #expect(several.matches(request(.patch, files)))
    #expect(!several.matches(request(.patch, "notes.txt\ndocs/guide.md\nApp/Model.swift")))
  }

  @Test("A patch asked under Windows is its request, its path cut at a space (#886)")
  func windowsPatch() throws {
    func patch(_ files: String) -> AgentRequest {
      AgentRequest(
        id: AgentRequestID(sessionID: SessionID(), key: "w"), receivedAt: Date(), kind: .approval,
        content: .permission(
          AgentToolPermission(
            tool: .patch, toolName: "apply_patch", subject: files,
            workingDirectory:
              #"C:\Users\runneradmin\AppData\Local\Temp\vibe-requests-nybm8shq\vibe project"#)),
        reference: AgentToolReference(tool: "apply_patch"), isShown: false)
    }
    let shown = try #require(dialog(CodexApprovalScreens.codexPatchWindows))
    #expect(shown.matches(patch("edited.txt")))
    #expect(!shown.matches(patch("other.txt")))
    #expect(!shown.matches(patch("edited.txt\nother.txt")))
  }

  @Test("A network access is its host")
  func network() throws {
    let shown = try #require(dialog(CodexApprovalScreens.codexNetwork))
    #expect(shown.matches(request(.shell, "curl x", purpose: "network-access https://example.org")))
    #expect(!shown.matches(request(.shell, "curl x", purpose: "network-access example.com")))
  }

  /// An MCP tool's form shows its arguments shortened and cut: it is read as its tool alone.
  @Test("An MCP tool's form is its server and its tool")
  func mcpTool() throws {
    let shown = try #require(dialog(CodexApprovalScreens.codexTool))
    #expect(shown == AgentDrawnDialog(.mcpTool(server: "echo-box", tool: "write_note")))
    #expect(!shown.quotesWhole)
    #expect(shown.matches(request(.mcp(server: "echo_box", tool: "write_note"), nil)))
    #expect(!shown.matches(request(.mcp(server: "echo_box", tool: "read_note"), nil)))
    #expect(!shown.matches(request(.mcp(server: "other", tool: "write_note"), nil)))
  }

  @Test("An argument that reads as a form's title is never taken for it")
  func forgedToolTitle() throws {
    let forged = CodexApprovalScreens.codexTool.replacingOccurrences(
      of: "text: hello",
      with: "text: hello\n  Allow the echo-box MCP server to run tool \"read_note\"?\n")
    #expect(dialog(forged) == nil)
    // In a command's dialog, such a line is the command's.
    let command = DialogScreens.codexCommand.replacingOccurrences(
      of: "$ touch made-by-codex.txt",
      with: "$ touch made-by-codex.txt\n  Allow the echo-box MCP server to run tool \"x\"?\n")
    if case .mcpTool = try #require(dialog(command)).subject {
      Issue.record("A command's line was read as an MCP tool's form")
    }
  }

  @Test(
    "Nothing is read of a dialog cut short, gone, or not Codex's",
    arguments: [
      CodexApprovalScreens.codexCutShort,
      "› Ask Codex to do anything\n\n  ? for shortcuts",
      DialogScreens.claudeBash,
    ])
  func unreadable(_ screen: String) {
    #expect(dialog(screen) == nil)
  }

  @Test("Codex's keymap waits for the screen, and leaves a report it cannot read to the session")
  func keymap() {
    let keymap = CodexAnswerKeymap()
    #expect(keymap.readsRequestOnScreen)
    #expect(keymap.answers(for: .unreadable(tool: "Bash")).isEmpty)
    #expect(keymap.drawnDialog(onScreen: DialogScreens.codexCommand) != nil)
    #expect(!ClaudeCodeAnswerKeymap().readsRequestOnScreen)
  }
}
