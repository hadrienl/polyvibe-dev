import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

/// What a path is on each platform (#487): checked on all three, since the rules for Windows are
/// pure text.
@Suite("Agent paths")
struct AgentPathTests {
  @Test(
    "A Windows path is absolute from a drive's root or a share, never relative to a drive",
    arguments: [
      (#"C:\Users\me\project"#, true), ("c:/Users/me", true), (#"D:\"#, true),
      (#"\\server\share\project"#, true), ("//server/share", true),
      ("C:project", false), (#"\Users\me"#, false), ("project", false), ("", false),
      ("1:\\x", false), ("/Users/me", false),
    ])
  func windowsAbsolute(path: String, absolute: Bool) {
    #expect(AgentPath.isAbsoluteOnWindows(path) == absolute)
  }

  @Test("A path is absolute the way this platform writes one")
  func absoluteHere() {
    #if os(Windows)
      #expect(AgentPath.isAbsolute(#"C:\Users\me"#))
      #expect(!AgentPath.isAbsolute("/Users/me"))
      #expect(AgentPath.searchPathSeparator == ";")
      #expect(AgentPath.joined(#"C:\npm"#, "claude.cmd") == #"C:\npm\claude.cmd"#)
      #expect(AgentPath.joined(#"C:\npm\"#, "claude.cmd") == #"C:\npm\claude.cmd"#)
    #else
      #expect(AgentPath.isAbsolute("/Users/me"))
      #expect(!AgentPath.isAbsolute(#"C:\Users\me"#))
      #expect(AgentPath.searchPathSeparator == ":")
      #expect(AgentPath.joined("/usr/bin", "claude") == "/usr/bin/claude")
    #endif
  }

  @Test("A name with a separator or a parent folder is no plain name")
  func plainNames() {
    #expect(AgentPath.isPlainName("019a-thread"))
    #expect(!AgentPath.isPlainName("a/b"))
    #expect(!AgentPath.isPlainName(".."))
    #if os(Windows)
      #expect(!AgentPath.isPlainName(#"a\b"#))
      #expect(!AgentPath.isPlainName("C:x"))
    #endif
  }

  @Test("A folder is written in Claude Code's permission rules as it matches it")
  func permissionRules() {
    #if os(Windows)
      #expect(AgentPath.permissionRulePath(#"C:\Users\me\x"#) == "/c/Users/me/x")
      #expect(ClaudeCodeArgumentBuilder.readRule(for: #"D:\work\"#) == "Read(//d/work/**)")
      #expect(ClaudeCodeArgumentBuilder.rule("Edit", for: "D:/work") == "Edit(//d/work/**)")
    #else
      #expect(ClaudeCodeArgumentBuilder.readRule(for: "/Users/me/x/") == "Read(//Users/me/x/**)")
    #endif
  }

  #if os(Windows)
    @Test("Codex's working folder is read out of a line, escaped once or twice")
    func codexWindowsDirectory() {
      var state = AgentTranscriptReader.FileProgress()
      AgentTranscriptReader.readCodex(
        line: Data(#"{"payload":{"cwd":"C:\\Users\\me\\app"}}"#.utf8), into: &state)
      AgentTranscriptReader.readCodex(
        line: Data(#"{"arguments":"{\"workdir\":\"D:\\\\w\\\\x\"}"}"#.utf8), into: &state)
      #expect(state.activity.workingDirectories == [#"C:\Users\me\app"#, #"D:\w\x"#])
    }
  #endif

  #if os(Linux)
    @Test("Without SHELL, the login shell is the account's own, from the user database")
    func linuxLoginShell() {
      let shell = AgentPath.defaultLoginShell
      #expect(shell.hasPrefix("/"))
      #expect(FileManager.default.isExecutableFile(atPath: shell))
    }
  #endif

  #if os(Windows)
    @Test("The home is USERPROFILE, which is what node's os.homedir() reads")
    func windowsHome() {
      #expect(
        AgentHomeDirectory.home(in: ["USERPROFILE": #"C:\Users\me"#, "HOME": "/home/me"])
          == #"C:\Users\me"#)
      #expect(
        ClaudeCodeHome.directory(environment: ["USERPROFILE": #"C:\Users\me"#]).path
          .hasSuffix(".claude"))
      #expect(
        AgentHomeDirectory.resolvedOverride(#"~\.codex-work"#, home: #"C:\Users\me"#)
          == #"C:\Users\me\.codex-work"#)
      #expect(
        AgentHomeDirectory.resolvedOverride(#"D:\codex"#, home: #"C:\Users\me"#) == #"D:\codex"#)
      #expect(AgentHomeDirectory.resolvedOverride("codex", home: #"C:\Users\me"#) == nil)
    }

    @Test("The variables Windows needs reach the agent, whatever the case of their name")
    func windowsEnvironment() {
      let environment = AgentEnvironmentPolicy.environment(
        base: [
          "Path": #"C:\Windows;C:\npm"#, "SystemRoot": #"C:\Windows"#, "APPDATA": #"C:\a"#,
          "PSMODULEPATH": #"C:\m"#, "SECRET_TOKEN": "x",
        ],
        overrides: ["PATH": #"C:\only"#])
      #expect(environment["PATH"] == #"C:\only"#)
      #expect(environment["Path"] == nil)
      #expect(environment["SystemRoot"] == #"C:\Windows"#)
      #expect(environment["APPDATA"] == #"C:\a"#)
      #expect(environment["PSMODULEPATH"] == #"C:\m"#)
      #expect(environment["SECRET_TOKEN"] == nil)
    }
  #endif
}

#if os(Windows)
  /// The executable search on Windows (#487): `PATHEXT`, npm's `.cmd`, `%APPDATA%\npm`.
  @Suite("Executable detection on Windows")
  struct WindowsExecutableLocatorTests {
    private let environment = [
      "Path": #"C:\Windows\System32;C:\tools"#,
      "PATHEXT": ".COM;.EXE;.BAT;.CMD;.VBS;.JS;.PS1",
      "APPDATA": #"C:\Users\me\AppData\Roaming"#,
      "USERPROFILE": #"C:\Users\me"#,
    ]

    private func locate(
      _ fileSystem: StubFileSystem, directories: [String] = [],
      environment: [String: String]? = nil
    ) async -> ExecutableLocation {
      await FileSystemExecutableLocator(
        fileSystem: fileSystem, environment: environment ?? self.environment
      ).locate(
        ExecutableSearchPlan(binaryName: "claude", candidateDirectories: directories))
    }

    @Test("npm's claude.cmd is found in %APPDATA%\\npm, before the inherited Path")
    func npmShim() async {
      let fileSystem = StubFileSystem(executables: [
        #"C:\Users\me\AppData\Roaming\npm\claude.cmd"#, #"C:\tools\claude.exe"#,
      ])
      let location = await locate(
        fileSystem, directories: CommandLineAgentSpecification.defaultCandidateDirectories)
      #expect(
        location
          == .found(
            path: #"C:\Users\me\AppData\Roaming\npm\claude.cmd"#, source: .candidateDirectory))
    }

    @Test("The native installer's claude.exe is found in ~\\.local\\bin")
    func nativeInstaller() async {
      let fileSystem = StubFileSystem(executables: [#"C:\Users\me\.local\bin\claude.exe"#])
      let location = await locate(
        fileSystem, directories: CommandLineAgentSpecification.defaultCandidateDirectories)
      #expect(
        location == .found(path: #"C:\Users\me\.local\bin\claude.exe"#, source: .candidateDirectory)
      )
    }

    @Test("Within a folder, PATHEXT's order wins: .exe before .cmd")
    func pathextOrder() async {
      let fileSystem = StubFileSystem(executables: [
        #"C:\tools\claude.cmd"#, #"C:\tools\claude.exe"#,
      ])
      #expect(
        await locate(fileSystem) == .found(path: #"C:\tools\claude.exe"#, source: .processPath))
    }

    @Test("The shell and PowerShell shims npm writes beside the .cmd are never run")
    func otherShimsIgnored() async {
      let fileSystem = StubFileSystem(nonExecutableFiles: [
        #"C:\tools\claude"#, #"C:\tools\claude.ps1"#,
      ])
      #expect(await locate(fileSystem) == .notFound)
      #expect(
        FileSystemExecutableLocator.fileNames(of: "claude", environment: environment)
          == ["claude.com", "claude.exe", "claude.bat", "claude.cmd"])
    }

    @Test("A folder naming a missing variable is skipped, not read as relative")
    func missingVariable() async {
      let fileSystem = StubFileSystem(executables: [#"npm\claude.cmd"#])
      var environment = self.environment
      environment["APPDATA"] = nil
      #expect(
        await locate(fileSystem, directories: [#"%APPDATA%\npm"#], environment: environment)
          == .notFound)
    }

    /// Codex looked for as the application does, on a computer whose registry adds nothing.
    private func codex(
      _ fileSystem: StubFileSystem, environment added: [String: String] = [:],
      excluding excluded: Set<String> = []
    ) async -> ExecutableSearch {
      let specification = CodexAgentProvider.specification
      var environment = self.environment.merging(added) { $1 }
      environment["LOCALAPPDATA"] = #"C:\Users\me\AppData\Local"#
      return await FileSystemExecutableLocator(
        fileSystem: fileSystem, environment: environment, refreshed: { $0 }
      ).search(
        ExecutableSearchPlan(
          binaryName: specification.binaryName,
          candidateDirectories: specification.candidateDirectories,
          fallbackDirectories: specification.fallbackDirectories,
          alternateBinaryNames: specification.alternateBinaryNames, excludedPaths: excluded))
    }

    @Test(
      "Codex is found where each of its installers leaves it",
      arguments: [
        #"C:\Users\me\AppData\Local\Programs\OpenAI\Codex\bin\codex.exe"#,
        #"C:\Users\me\AppData\Local\Volta\bin\codex.cmd"#,
        #"C:\Users\me\AppData\Local\pnpm\bin\codex.cmd"#,
        #"C:\Users\me\AppData\Local\pnpm\codex.cmd"#,
        #"C:\Users\me\AppData\Roaming\fnm\aliases\default\codex.cmd"#,
        #"C:\Users\me\.codex\packages\standalone\current\bin\codex.exe"#,
      ])
    func codexInstallers(path: String) async {
      let search = await codex(StubFileSystem(executables: [path]))
      #expect(search.location == .found(path: path, source: .candidateDirectory))
    }

    @Test("WinGet without a link: the package's folder, and the name of the archive's file")
    func winGetPackage() async {
      let packages = #"C:\Users\me\AppData\Local\Microsoft\WinGet\Packages"#
      let path = packages + #"\OpenAI.Codex_Source\codex-x86_64-pc-windows-msvc.exe"#
      let search = await codex(
        StubFileSystem(
          executables: [path], folders: [packages: ["Other_Source", "OpenAI.Codex_Source"]]))
      #expect(search.location == .found(path: path, source: .candidateDirectory))
    }

    @Test("The desktop application's copy: the newest, after the user's Path, past one that failed")
    func desktopCopies() async {
      let bin = #"C:\Users\me\AppData\Local\OpenAI\Codex\bin"#
      let new = bin + #"\b2\codex.exe"#
      let old = bin + #"\a1\codex.exe"#
      let folders = [bin: [".staging-c3", "b2", "a1"]]
      let copies = StubFileSystem(
        executables: [new, old, bin + #"\.staging-c3\codex.exe"#], folders: folders)
      #expect(await codex(copies).location == .found(path: new, source: .candidateDirectory))
      #expect(
        await codex(copies, excluding: [new]).location
          == .found(path: old, source: .candidateDirectory))
      let both = StubFileSystem(
        executables: [new, #"C:\tools\codex-x86_64-pc-windows-msvc.exe"#], folders: folders)
      #expect(
        await codex(both).location
          == .found(path: #"C:\tools\codex-x86_64-pc-windows-msvc.exe"#, source: .processPath))
    }

    @Test("A Store alias is left aside, and said; the folders searched are listed")
    func storeAlias() async {
      let alias = #"C:\tools\codex.exe"#
      let search = await codex(StubFileSystem(executables: [alias], storeAliases: [alias]))
      #expect(search.location == .notFound)
      #expect(search.skipped == [AgentSearchAttempt(path: alias, reason: .storeAlias)])
      #expect(search.folders.contains(#"C:\tools"#))
      #expect(search.folders.contains(#"C:\Users\me\AppData\Local\OpenAI\Codex\bin\*"#))
      #expect(!search.folders.contains { $0.contains("%") })
    }

    @Test("This computer's registry gives a Path with Windows in it")
    func registry() {
      let path = WindowsRegistry.environment().machine.first { $0.key.lowercased() == "path" }
      #expect(path?.value.lowercased().contains("system32") == true)
      let refreshed = AgentSearchEnvironment.refreshed(["Path": #"C:\only"#])["Path"]
      #expect(refreshed?.hasPrefix(#"C:\only;"#) == true)
      #expect(refreshed?.lowercased().contains(#":\windows\system32"#) == true)
      #expect(!WindowsRegistry.isStoreAlias(#"C:\Windows\System32\cmd.exe"#))
    }

    @Test("No login shell is asked: Explorer hands over the user's Path")
    func noLoginShell() async {
      let probe = StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: #"C:\x\claude.exe"#)))
      let location = await FileSystemExecutableLocator(
        fileSystem: StubFileSystem(), environment: environment, probe: probe
      ).locate(ExecutableSearchPlan(binaryName: "claude"))
      #expect(location == .notFound)
      #expect(probe.invocations.isEmpty)
    }
  }
#endif
