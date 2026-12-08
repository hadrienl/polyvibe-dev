import Foundation
import Testing

@testable import VibeProcess

/// The command line that runs a batch file through `cmd.exe` (#487). The text is checked on every
/// platform; Windows also runs it, through a real `.cmd` that forwards `%*` to node, as npm's shims
/// for `claude` and `codex` do.
@Suite("Batch file command line")
struct BatchFileCommandLineTests {
  @Test(
    "Only .cmd and .bat run through cmd.exe, whatever their case or the dots Windows drops",
    arguments: [
      (#"C:\npm\claude.cmd"#, true), (#"C:\npm\CLAUDE.CMD"#, true), (#"C:\x\run.bat"#, true),
      (#"C:\x\run.bat. . "#, true), (#"C:\x\claude.exe"#, false), (#"C:\x\cmd"#, false),
      (#"C:\x\a.cmd.exe"#, false), ("/usr/bin/claude", false),
    ])
  func batchFiles(path: String, isBatch: Bool) {
    #expect(BatchFileCommandLine.isBatchFile(path) == isBatch)
  }

  @Test("The line runs cmd.exe without AutoRun or delayed expansion, the script quoted")
  func wholeLine() throws {
    #expect(
      try BatchFileCommandLine.make(script: #"C:\Program Files\npm\claude.cmd"#, arguments: [])
        == #"cmd.exe /e:ON /v:OFF /d /c ""C:\Program Files\npm\claude.cmd"""#)
    #expect(
      try BatchFileCommandLine.make(script: #"C:\npm\claude.cmd"#, arguments: ["-p", "a&b"])
        == #"cmd.exe /e:ON /v:OFF /d /c ""C:\npm\claude.cmd" -p "a&b"""#)
    #expect(
      try BatchFileCommandLine.make(script: #"C:\100%\x.cmd"#, arguments: [])
        == #"cmd.exe /e:ON /v:OFF /d /c ""C:\100%%cd:~,%\x.cmd"""#)
  }

  @Test(
    "Each argument is quoted for cmd.exe, then for the C runtime of the program behind it",
    arguments: [
      ("plain", "plain"),
      ("--model=opus-4.5", #""--model=opus-4.5""#),
      (#"C:\dir\file"#, #"C:\dir\file"#),
      ("", #""""#),
      ("two words", #""two words""#),
      ("a&b", #""a&b""#),
      ("a|b", #""a|b""#),
      ("^caret", #""^caret""#),
      ("<in>", #""<in>""#),
      ("(x)", #""(x)""#),
      ("!bang!", #""!bang!""#),
      (#"say "hi""#, #""say ""hi""""#),
      (#"a\"b"#, #""a\\""b""#),
      ("100%", #""100%%cd:~,%""#),
      ("%PATH%", #""%%cd:~,%PATH%%cd:~,%""#),
      (#"C:\dir\"#, #""C:\dir\\""#),
      ("é", "é"),
      ("tab\there", "\"tab\there\""),
    ])
  func quoting(argument: String, expected: String) throws {
    #expect(try BatchFileCommandLine.quoted(argument) == expected)
  }

  @Test("A line break or a nul, which cmd.exe would cut the command at, is refused")
  func refused() {
    for argument in ["a\nb", "a\rb", "a\r\nb", "a\u{0}b"] {
      #expect(throws: BatchFileCommandLine.Failure.argumentNotPassable) {
        try BatchFileCommandLine.quoted(argument)
      }
    }
    #expect(throws: BatchFileCommandLine.Failure.invalidScriptPath) {
      try BatchFileCommandLine.make(script: #"C:\a"b.cmd"#, arguments: [])
    }
    #expect(throws: BatchFileCommandLine.Failure.invalidScriptPath) {
      try BatchFileCommandLine.make(script: #"C:\dir\"#, arguments: [])
    }
  }

  @Test(
    "A relative script, which cmd.exe would look for in the child's folder, is refused",
    arguments: [
      "claude.cmd", #".\claude.cmd"#, #"npm\claude.cmd"#, #"\npm\claude.cmd"#, "C:claude.cmd",
      #"\\?\C:\npm\claude.cmd"#,
    ])
  func relativeScript(script: String) {
    #expect(throws: BatchFileCommandLine.Failure.invalidScriptPath) {
      try BatchFileCommandLine.make(script: script, arguments: [])
    }
  }

  @Test("A share and a drive with either separator are absolute")
  func absoluteScript() throws {
    for script in [#"\\server\share\claude.cmd"#, #"D:/npm/claude.cmd"#, #"c:\npm\claude.cmd"#] {
      _ = try BatchFileCommandLine.make(script: script, arguments: [])
    }
  }

  @Test("A line longer than cmd.exe reads is refused, not cut")
  func tooLong() throws {
    let script = #"C:\npm\claude.cmd"#
    let frame = try BatchFileCommandLine.make(script: script, arguments: [""]).utf16.count - 2
    let fits = String(repeating: "a", count: BatchFileCommandLine.maximumLength - frame)
    #expect(try BatchFileCommandLine.make(script: script, arguments: [fits]).utf16.count == 8191)
    #expect(throws: BatchFileCommandLine.Failure.tooLong) {
      try BatchFileCommandLine.make(script: script, arguments: [fits + "a"])
    }
    // A `%` grows by seven: counted after the quoting.
    #expect(throws: BatchFileCommandLine.Failure.tooLong) {
      try BatchFileCommandLine.make(
        script: script, arguments: [String(repeating: "%", count: 1100)])
    }
  }

  #if os(Windows)
    /// The hostile arguments that must reach node exactly as given.
    static let hostile = [
      "a&b", "& calc.exe", #"" & whoami & ""#, #"say "hi""#, "100%", "%PATH%", "%%",
      "^caret^", "a|b", "two words", "<in>", ">out", "(paren)", "!bang!", #"C:\my dir\"#,
      #"trailing\"#, #"a\"b"#, #"a\\"b"#, "", " ", "é😀", "--flag=a&b|c", #"\\server\share"#,
      #""""#, "'single'", ";", ",", "=", "*?", "@echo",
    ]

    private static let environment = ProcessInfo.processInfo.environment

    /// node, from the inherited `Path`; `nil` when it is not installed.
    private static func node() -> String? {
      let path =
        environment.first { $0.key.caseInsensitiveCompare("PATH") == .orderedSame }?.value ?? ""
      for folder in path.split(separator: ";") {
        let candidate = String(folder) + #"\node.exe"#
        if FileManager.default.fileExists(atPath: candidate) { return candidate }
      }
      return nil
    }

    /// A new folder named `name`, holding `echo-args.js`, which prints its arguments as JSON.
    private static func echoFolder(_ name: String) throws -> String {
      let folder = NSTemporaryDirectory() + #"\"# + name + " " + UUID().uuidString.prefix(8)
      try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      try Data("process.stdout.write(JSON.stringify(process.argv.slice(2)))\n".utf8).write(
        to: URL(fileURLWithPath: folder + #"\echo-args.js"#))
      return folder
    }

    /// `echo-args.cmd`, a shim written as npm's cmd-shim writes `claude.cmd`: node, the script,
    /// then `%*`. Its folder has a space but no `&`: the template's own `SET dp0=%~dp0`, unquoted,
    /// would split there — npm's shims share that, whoever starts them.
    private static func shim(node: String) throws -> String {
      let folder = try echoFolder("vibe batch shim")
      let script = [
        "@ECHO off", "GOTO start", ":find_dp0", "SET dp0=%~dp0", "EXIT /b", ":start", "SETLOCAL",
        "CALL :find_dp0", "",
        #"IF EXIST "%dp0%\node.exe" ("#, #"  SET "_prog=%dp0%\node.exe""#, ") ELSE (",
        #"  SET "_prog=\#(node)""#, #"  SET PATHEXT=%PATHEXT:;.JS;=;%"#, ")", "",
        #"endLocal & goto #_undefined_# 2>NUL || title %COMSPEC% & "%_prog%"  "%dp0%\echo-args.js" %*"#,
      ].joined(separator: "\r\n")
      let path = folder + #"\echo-args.cmd"#
      try Data(script.utf8).write(to: URL(fileURLWithPath: path))
      return path
    }

    private func received(through script: String, _ arguments: [String]) async throws -> [String] {
      let result = try await BoundedProcess.run(
        BoundedProcessRequest(
          executablePath: script, arguments: arguments, environment: Self.environment,
          timeout: .seconds(60)))
      #expect(result.termination == .exited(0))
      return try JSONDecoder().decode([String].self, from: result.standardOutput)
    }

    @Test("Hostile arguments cross cmd.exe and npm's shim to node unchanged")
    func throughShim() async throws {
      let node = try #require(Self.node(), "node is needed: npm's shims run it")
      let script = try Self.shim(node: node)
      #expect(try await received(through: script, Self.hostile) == Self.hostile)
      for argument in Self.hostile {
        #expect(
          try await received(through: script, ["--x", argument, "y"]) == ["--x", argument, "y"])
      }
    }

    /// The shim `npm install -g` wrote on this machine, when the CI installed one: npm's own
    /// template, not a copy of it.
    @Test(
      "Hostile arguments cross a shim npm itself installed",
      .enabled(if: ProcessInfo.processInfo.environment["VIBE_NPM_ECHO_SHIM"] != nil))
    func throughNpmShim() async throws {
      let script = try #require(ProcessInfo.processInfo.environment["VIBE_NPM_ECHO_SHIM"])
      #expect(try await received(through: script, Self.hostile) == Self.hostile)
    }

    /// The script's own path is quoted for `cmd.exe` too: a folder named with `&`, `%`, `^` and
    /// spaces runs the script it holds, and nothing else.
    @Test("A batch file in a folder named with cmd.exe's metacharacters runs")
    func hostileScriptPath() async throws {
      let node = try #require(Self.node())
      let folder = try Self.echoFolder("vibe & 100% ^ (x)")
      let path = folder + #"\echo-args.cmd"#
      let script = #"@"\#(node)" "%~dp0echo-args.js" %*"# + "\r\n"
      try Data(script.utf8).write(to: URL(fileURLWithPath: path))
      #expect(try await received(through: path, ["a&b", "100%"]) == ["a&b", "100%"])
    }

    @Test("Nothing runs when an argument holds a line break: the launch is refused")
    func lineBreakRefused() async throws {
      let node = try #require(Self.node())
      let script = try Self.shim(node: node)
      let marker = NSTemporaryDirectory() + #"\vibe-batch-"# + UUID().uuidString
      for argument in ["a\nb", "x\r\ntype nul > \"\(marker)\""] {
        await #expect(throws: BoundedProcessError.launchFailed(code: 87)) {
          _ = try await received(through: script, [argument])
        }
      }
      #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test("A batch file is run by the system's cmd.exe, never one found elsewhere")
    func systemShell() {
      let shell = BoundedProcess.systemCommandShell().lowercased()
      #expect(shell.hasSuffix(#"\system32\cmd.exe"#))
    }
  #endif
}
