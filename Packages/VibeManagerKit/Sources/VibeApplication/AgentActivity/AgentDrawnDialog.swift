import Foundation
import VibeDomain

/// What a CLI says of a dialog it has just drawn (#273), enough to tell which reported request it
/// is: Codex's notification quotes the start of a command, a file, or an MCP server — and the
/// dialog itself, read off the screen, shows all of what it asks (#283).
public struct AgentDrawnDialog: Hashable, Sendable {
  public enum Subject: Hashable, Sendable {
    /// A command starting with this, as its report gives it: the dialog quoted it cut short.
    case commandStart(String)
    /// This command, quoted whole (#280).
    case command(String)
    /// A patch touching this file.
    case file(String)
    /// A patch touching several files.
    case files
    /// A tool of this MCP server.
    case server(String)
    /// This command, as the dialog shows it: wrapped to the terminal's width, where a line may
    /// break inside a word or in place of a space (#283).
    case shownCommand(String)
    /// A patch writing to these paths, absolute, as the dialog shows them: wrapped as a command.
    case patch(Set<String>)
    /// An access to this host.
    case host(String)
    /// This tool of this MCP server, as its form names them: not its arguments, which it shows
    /// cut short.
    case mcpTool(server: String, tool: String)
    /// This tool of this MCP server asked to use this app, as Codex's Computer Use words its form
    /// (#603): the app names the request whole.
    case computerUse(server: String, tool: String, app: String)
    /// The CLI's own update, offered before it starts.
    case update
    case terminalInput(sessionID: String, input: String)
  }

  public let subject: Subject

  public init(_ subject: Subject) {
    self.subject = subject
  }

  /// Whether the dialog quotes all of what it asks: only then can it name one request for sure
  /// (#280). The start of a command, a file's name or a server's may be another request's; what
  /// the dialog shows on screen is all of it (#283).
  public var quotesWhole: Bool {
    switch subject {
    case .commandStart, .file, .files, .server, .mcpTool: return false
    case .update: return true
    case .terminalInput, .command, .shownCommand, .patch, .host, .computerUse: return true
    }
  }

  /// Whether `request` is the one whose dialog this is, or may be.
  public func matches(_ request: AgentRequest) -> Bool {
    if case .update = subject {
      guard case .inTerminal(let prompt) = request.content else { return false }
      return prompt.kind == .update
    }
    guard case .permission(let permission) = request.content else { return false }
    switch (subject, permission.tool) {
    case (.terminalInput(let sessionID, let input), .terminalInput):
      return permission.terminalSessionID == sessionID && permission.subject == input
    case (.commandStart(let start), .shell):
      return !start.isEmpty && permission.subject?.hasPrefix(start) == true
    case (.command(let command), .shell):
      return !command.isEmpty && permission.subject == command
    case (.file(let file), .patch):
      // Whole path components: `Model.swift` is not `App/SubModel.swift` (#280).
      let isWindows = Self.isOnWindows(permission)
      let named = isWindows ? Self.withSlashes(file) : file
      return !file.isEmpty
        && permission.subject?.split(separator: "\n").contains {
          let path = isWindows ? Self.withSlashes(String($0)) : String($0)
          return path == named || path.hasSuffix("/" + named)
        } == true
    case (.files, .patch):
      return true
    case (.server(let name), .mcp(let server, _)):
      return Self.serverKey(name) == Self.serverKey(server)
    case (.shownCommand(let command), .shell):
      // A network access is drawn without its command (#283).
      guard permission.purpose?.hasPrefix(Self.networkPurpose) != true,
        let subject = permission.subject
      else { return false }
      // A request the screen made is what it read, line for line: `rm -rf ~/old` is not
      // `rm -rf ~` then `/old`, which fits it but for a blank (#541).
      if request.id.isReadOffScreen { return subject == command }
      return Self.fits(subject, shownAs: command)
    case (.patch(let destinations), .patch):
      let isWindows = Self.isOnWindows(permission)
      let shown = Set(
        destinations.map { Self.withoutBlanks(isWindows ? Self.withSlashes($0) : $0) })
      return !shown.isEmpty
        && Set(Self.paths(of: permission).map(Self.withoutBlanks)) == shown
    case (.host(let host), .shell):
      guard let purpose = permission.purpose, purpose.hasPrefix(Self.networkPurpose) else {
        return false
      }
      let target = Self.host(of: String(purpose.dropFirst(Self.networkPurpose.count)))
      let shown = Self.host(of: host)
      return !shown.isEmpty && target == shown
    case (.mcpTool(let name, let shown), .mcp(let server, let tool)):
      return Self.serverKey(name) == Self.serverKey(server)
        && Self.serverKey(shown) == Self.serverKey(tool)
    case (.computerUse(let name, let shown, let app), .mcp(let server, let tool)):
      return Self.serverKey(name) == Self.serverKey(server)
        && Self.serverKey(shown) == Self.serverKey(tool) && permission.subject == app
    default:
      return false
    }
  }

  /// Whether a dialog read off the screen can name `request`: a command, a patch, a network
  /// access (#283). An MCP tool's form names its server and its tool, not its arguments: it names
  /// the request only while no other call of the same tool waits, which the screen's reading
  /// checks against the whole queue.
  public static func showsWhole(_ request: AgentRequest) -> Bool {
    guard case .permission(let permission) = request.content else { return false }
    switch permission.tool {
    case .shell, .patch, .mcp, .terminalInput: return true
    default: return false
    }
  }

  /// What a network access says it is for, in Codex's report: `network-access <target>`.
  static let networkPurpose = "network-access "

  /// A text with every blank taken out: what is left once a terminal has wrapped it.
  static func withoutBlanks(_ text: String) -> String {
    text.filter { !$0.isWhitespace }
  }

  /// Whether `command` is what the dialog shows over `shown`'s lines: each line word for word,
  /// blank for blank, and between two of them nothing, or only blanks — a line wrapped inside a
  /// word, in place of a space, a newline of the command itself, its indent taken off. A tab takes
  /// no room in Codex's dialog: `then<tab>echo` is drawn `thenecho` (0.179, #915). A command that
  /// has none, waiting too, fits as well: neither is then the only one, and nothing is typed.
  static func fits(_ command: String, shownAs shown: String) -> Bool {
    fitsAsReported(command, shownAs: shown)
      || (command.contains("\t") && fitsAsReported(withoutTabs(command), shownAs: shown))
  }

  static func withoutTabs(_ command: String) -> String {
    command.replacingOccurrences(of: "\t", with: "")
  }

  /// Whether `request` is the dialog's only once the tabs Codex does not draw are taken off its
  /// command: the dialog may then be that of a command reported without them.
  func matchesOnlyWithoutTabs(_ request: AgentRequest) -> Bool {
    guard case .shownCommand(let shown) = subject, matches(request),
      case .permission(let permission) = request.content, let command = permission.subject
    else { return false }
    return !Self.fitsAsReported(command, shownAs: shown)
  }

  private static func fitsAsReported(_ command: String, shownAs shown: String) -> Bool {
    let lines = shown.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard !lines.isEmpty else { return false }
    let pattern =
      #"\A\s*"# + lines.map(NSRegularExpression.escapedPattern(for:)).joined(separator: #"\s*"#)
      + #"\s*\z"#
    guard let expression = try? NSRegularExpression(pattern: pattern) else { return false }
    return expression.firstMatch(in: command, range: NSRange(command.startIndex..., in: command))
      != nil
  }

  /// The files a patch writes to, made absolute against its working directory as Codex shows
  /// them: `notes.txt` in `/proj` is `/proj/notes.txt`.
  static func paths(of permission: AgentToolPermission) -> [String] {
    let files = permission.subject?.split(separator: "\n").map(String.init) ?? []
    if isOnWindows(permission) {
      return files.map { windowsPath($0, in: permission.workingDirectory) }
    }
    return files.map { file in
      if LocalPath.isAbsolute(file) { return URL(fileURLWithPath: file).standardized.path }
      guard let directory = permission.workingDirectory else { return file }
      return URL(fileURLWithPath: directory).appendingPathComponent(file).standardized.path
    }
  }

  /// Whether `permission` is asked in a Windows folder, `C:\proj` or `\\server\proj`: Codex shows
  /// its paths with `\`, where the patch's own are mostly written with `/` (#886). Told by the
  /// folder rather than by the platform: elsewhere, `\` is a character of a file's name.
  static func isOnWindows(_ permission: AgentToolPermission) -> Bool {
    guard let directory = permission.workingDirectory else { return false }
    return !directory.hasPrefix("/") && LocalPath.isAbsoluteOnWindows(directory)
  }

  /// `C:\proj\notes.txt` as `C:/proj/notes.txt`: the two are one path on Windows.
  static func withSlashes(_ path: String) -> String {
    String(path.map { $0 == "\\" ? "/" : $0 })
  }

  /// `file` made absolute against `directory`, its `.` and `..` resolved, written with `/`.
  static func windowsPath(_ file: String, in directory: String?) -> String {
    let isAbsolute = LocalPath.isAbsoluteOnWindows(file)
    let path = withSlashes(isAbsolute ? file : (directory ?? "") + "/" + file)
    var parts: [Substring] = []
    for part in path.split(separator: "/") where part != "." {
      if part != ".." {
        parts.append(part)
      } else if parts.count > 1 {
        parts.removeLast()
      }
    }
    return (path.hasPrefix("//") ? "//" : "") + parts.joined(separator: "/")
  }

  /// The host of a network target: `https://example.org:443/x` is `example.org`, `[::1]:80` is
  /// `::1`.
  static func host(of target: String) -> String {
    var rest = Substring(target.trimmingCharacters(in: .whitespaces))
    if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
    if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
      return rest[rest.index(after: rest.startIndex)..<close].lowercased()
    }
    if rest.hasPrefix("\""), rest.hasSuffix("\""), rest.count >= 2 {
      rest = rest.dropFirst().dropLast()
    }
    rest = rest.prefix { $0 != "/" && $0 != ":" }
    return rest.lowercased()
  }

  /// A server named in a tool's name (`prisme_ai_builder`) and in a dialog (`prisme-ai-builder`).
  static func serverKey(_ name: String) -> String {
    name.lowercased().filter { $0.isLetter || $0.isNumber }
  }
}
