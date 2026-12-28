import Foundation
import VibeApplication

/// Which request the approval dialog Codex draws last is, read off the screen (#283).
///
/// Codex's notification quotes a command cut short, a file's name, a server's: two requests can
/// fit it. The dialog itself shows all of it — the command whole, every file's path, the host —
/// as `tui/src/bottom_pane/approval_overlay.rs` draws it in 0.159, wrapped to the terminal's width.
/// When the terminal is too short for it, Codex leaves out the top of what it asks and says how
/// many lines it left out: then nothing is read.
///
/// An MCP tool's form names its server and its tool, but shows its arguments shortened, cut, and
/// not all of them (`mcp_server_elicitation.rs`): it is read as the tool alone, which names a
/// request only while no other call of it waits.
///
/// Computer Use asks in the same form, in its own words — `Allow Computer Use to use "Notes"?` —
/// for its `js` tool of `cua_repl`, before it touches an app (0.171). No hook reports it, only the
/// notification `Approval requested by cua_repl`: the screen makes a request of it (#603).
enum CodexDrawnDialogReading {
  static let commandTitle = "Would you like to run the following command?"
  static let editsTitle = "Would you like to make the following edits?"
  static let destination = "Destination:"

  /// The dialog the screen ends on, or `nil` when it does not end on one of Codex's approvals, or
  /// shows only part of what it asks.
  static func dialog(onScreen text: String) -> AgentDrawnDialog? {
    guard AgentDialogScreen(screen: text) != nil else { return nil }
    if update(onScreen: text) != nil { return AgentDrawnDialog(.update) }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    guard let options = lines.lastIndex(where: isFirstOption) else { return nil }
    if let start = lines[..<options].lastIndex(where: {
      $0.hasPrefix("Would you like to send input to terminal ")
    }) {
      guard
        let match = lines[start].wholeMatch(
          of: #/Would you like to send input to terminal ([0-9]+)\?/#),
        let inputStart = lines[(start + 1)..<options].firstIndex(where: { $0.hasPrefix("Input: ") }
        ),
        !lines[start..<options].contains(where: isLeftOut)
      else { return nil }
      let quoted =
        ([String(lines[inputStart].dropFirst(7))]
        + lines[(inputStart + 1)..<options]).joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let input = try? JSONDecoder().decode(String.self, from: Data(quoted.utf8)) else {
        return nil
      }
      return AgentDrawnDialog(.terminalInput(sessionID: String(match.1), input: input))
    }
    // An MCP tool's form draws the tool's arguments under its title, and an argument may read as
    // a title: the form is read only from the one such line on screen, and never inside another
    // dialog, whose own lines — a command's — may read so as well.
    let toolTitles = lines[..<options].indices.filter { toolTitle(lines[$0]) != nil }
    let other = lines[..<options].lastIndex(where: isTitle)
    if let first = toolTitles.first, other == nil {
      guard toolTitles.count == 1, let tool = toolTitle(lines[first]) else { return nil }
      if let app = computerUseApp(inTitle: lines[first]) {
        let server = computerUseServer(in: lines[..<first]) ?? tool.server
        return AgentDrawnDialog(.computerUse(server: server, tool: tool.tool, app: app))
      }
      return AgentDrawnDialog(.mcpTool(server: tool.server, tool: tool.tool))
    }
    guard let start = other else { return nil }
    // A command's or a patch's title fits a line; a host's runs on until a blank one.
    let titleEnd =
      [commandTitle, editsTitle].contains(lines[start])
      ? start + 1 : lines[start..<options].firstIndex(where: \.isEmpty) ?? options
    let title = lines[start..<titleEnd].joined(separator: " ")
    let header = Array(lines[titleEnd..<options])
    guard !header.contains(where: isLeftOut) else { return nil }
    switch title {
    case commandTitle:
      guard let dollar = header.firstIndex(where: { $0.hasPrefix("$ ") }) else { return nil }
      let command = ([String(header[dollar].dropFirst(2))] + header[(dollar + 1)...])
        .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      return command.isEmpty ? nil : AgentDrawnDialog(.shownCommand(command))
    case editsTitle:
      let paths = destinations(in: header)
      return paths.isEmpty ? nil : AgentDrawnDialog(.patch(paths))
    default:
      return quoted(in: title, after: "network access to ").map { AgentDrawnDialog(.host($0)) }
    }
  }

  /// The update Codex offers as it starts, `Update available · 0.159.2 → 0.162.1`, by its
  /// versions — empty when they cannot be read — or `nil` when the screen does not end on it: its
  /// options `Update now`, `Skip`, `Skip until next version` under its title.
  static func update(onScreen text: String) -> String? {
    guard let screen = AgentDialogScreen(screen: text),
      screen.options.first?.label.hasPrefix("Update now") == true,
      screen.option(where: { $0 == "Skip" }) != nil,
      screen.option(where: { $0 == "Skip until next version" }) != nil
    else { return nil }
    let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let title = lines.last(where: { $0.hasPrefix("Update available") }) else { return nil }
    let versions = title.dropFirst("Update available".count).drop { " ·".contains($0) }
    return String(versions)
  }

  /// Whether the prompt is drawn at the foot of the screen, under no dialog: `› Ask Codex to do
  /// anything`, then its model and its hints. A dialog's options start with the same pointer,
  /// numbered, and the trust or update dialog of its start draws no prompt under them.
  static func promptAtRest(onScreen text: String) -> Bool {
    let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard !AgentPanelRecognition.showsPanel(screen: text),
      let prompt = lines.suffix(promptFooterLines + 1).lastIndex(where: { $0.hasPrefix("›") })
    else { return false }
    return lines[prompt].firstMatch(of: #/\A›\s*\d+\./#) == nil
  }

  /// What Codex draws under its prompt at most: a line of its model and folder, one of hints.
  static let promptFooterLines = 3

  /// `› 1. Yes, proceed (y)`, `1. Allow`: where the options start.
  static func isFirstOption(_ line: String) -> Bool {
    line.hasPrefix("› 1. ") || line.hasPrefix("1. ")
  }

  static func isTitle(_ line: String) -> Bool {
    line == commandTitle || line == editsTitle
      || line.hasPrefix("Do you want to approve network access to ")
      || line.hasPrefix("Do you want to allow network access to ")
  }

  /// `Allow the echo-box MCP server to run tool "write_note"?`: the server and the tool.
  /// Computer Use's own title is its tool's.
  static func toolTitle(_ line: String) -> (server: String, tool: String)? {
    if computerUseApp(inTitle: line) != nil {
      return (computerUseServer, computerUseTool)
    }
    return line.wholeMatch(of: #/Allow the (.+) MCP server to run tool "(.+)"\?/#).map {
      (String($0.1), String($0.2))
    }
  }

  /// The server and the tool Codex's Computer Use runs, `mcp__cua_repl__js` to the hooks: the
  /// server is read off the form when it names it.
  static let computerUseServer = "cua_repl"
  static let computerUseTool = "js"

  /// `Server: cua_repl (environment local)`, drawn above Computer Use's title in its form: the
  /// server it names, or `nil` when the form names none — as in the report of #603.
  static func computerUseServer(in lines: ArraySlice<String>) -> String? {
    let field = lines.lastIndex(where: { $0.hasPrefix("Field ") }) ?? lines.startIndex
    guard let line = lines[field...].last(where: { $0.hasPrefix("Server: ") }) else { return nil }
    let named = line.dropFirst("Server: ".count).prefix { $0 != " " && $0 != "(" }
    return named.isEmpty ? nil : String(named)
  }

  /// `Allow Computer Use to use "J-Method"?`: the app.
  static func computerUseApp(inTitle line: String) -> String? {
    line.wholeMatch(of: #/Allow Computer Use to use "(.+)"\?/#).map { String($0.1) }
  }

  /// The permission Computer Use asks on screen, which no hook reports (#603): to use the app its
  /// title names, through its tool. `nil` when the screen does not end on its form, read whole.
  static func computerUse(onScreen text: String) -> AgentRequestNotice? {
    guard case .computerUse(let server, let tool, let app)? = dialog(onScreen: text)?.subject
    else { return nil }
    let title = #"Allow Computer Use to use "\#(app)"?"#
    let toolName = "mcp__\(server)__\(tool)"
    return AgentRequestNotice(
      content: .permission(
        AgentToolPermission(
          tool: .mcp(server: server, tool: tool), toolName: toolName, subject: app,
          purpose: title)),
      reference: AgentToolReference(tool: toolName), isShown: true)
  }

  /// `[… 9 lines] ctrl+a view all`: the top of what the dialog asks is not drawn.
  static func isLeftOut(_ line: String) -> Bool {
    line.hasPrefix("[…") || line.hasPrefix("[...")
  }

  /// The lines Codex counts in what its dialog asks, when it leaves some out: `[… 37 lines] ⌃a view
  /// all` right above the options (0.179, #915). `nil` when the screen ends on no such dialog.
  static func linesOfCutDialog(onScreen text: String) -> Int? {
    guard AgentDialogScreen(screen: text) != nil else { return nil }
    let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard let options = lines.lastIndex(where: isFirstOption), options > 0,
      let count = lines[options - 1].prefixMatch(of: #/\[(?:…|\.\.\.) ([0-9]{1,6}) lines?\]/#)
    else { return nil }
    return Int(count.1)
  }

  /// Every path after a `Destination:`, its wrapped lines joined, up to a blank line or the next.
  static func destinations(in header: [String]) -> Set<String> {
    var paths: Set<String> = []
    var current: String?
    for line in header {
      if line.hasPrefix(destination) {
        if let current, !current.isEmpty { paths.insert(current) }
        current = String(line.dropFirst(destination.count))
      } else if line.isEmpty {
        if let current, !current.isEmpty { paths.insert(current) }
        current = nil
      } else if let path = current {
        current = path + line
      }
    }
    if let current, !current.isEmpty { paths.insert(current) }
    return Set(paths.map { $0.trimmingCharacters(in: .whitespaces) })
  }

  /// `Do you want to approve network access to "example.org"?` gives `example.org`.
  static func quoted(in title: String, after words: String) -> String? {
    guard let range = title.range(of: words) else { return nil }
    var rest = title[range.upperBound...]
    if rest.hasSuffix("?") { rest = rest.dropLast() }
    if rest.hasPrefix("\""), rest.hasSuffix("\""), rest.count >= 2 {
      rest = rest.dropFirst().dropLast()
    }
    let host = rest.trimmingCharacters(in: .whitespaces)
    return host.isEmpty ? nil : host
  }
}
