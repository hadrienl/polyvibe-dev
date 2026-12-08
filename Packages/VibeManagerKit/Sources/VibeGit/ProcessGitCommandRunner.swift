import Foundation
import VibeApplication
import VibeProcess

#if os(Windows)
  import WinSDK
#endif

/// Runs the system's `git`, with an array of arguments and never through a shell.
///
/// Every command it is asked for is plumbing — `rev-parse`, `reflog`, `status --porcelain -z` —
/// whose output is stable across versions and parses without heuristics. The environment is an
/// allowlist, Git is told never to prompt, and reads take no optional lock, so inspecting a
/// repository an agent is committing in never collides with it.
///
/// A repository is only ever read, and it may be one the user merely opened: its local
/// configuration is not trusted to run anything. `hardeningOptions` switch off its monitor and its
/// folder of hooks; before a `status`, `FilterConfiguration` switches off its filter drivers, the
/// aliases and Git LFS extensions a filter could reach, and the hooks it declares by name; and no
/// command fetches a missing object from a remote of its choosing (`GIT_NO_LAZY_FETCH`).
public struct ProcessGitCommandRunner: GitCommandRunner {
  private let executable: GitExecutable
  private let timeout: Duration
  private let diagnostics: any DiagnosticLog
  private let inherited: [String: String]

  /// `inherited` is the environment the allowlist is taken from: the application's, or a test's
  /// with a `HOME` of its own.
  public init(
    candidates: [String] = ProcessGitCommandRunner.defaultCandidates,
    timeout: Duration = .seconds(120),
    diagnostics: any DiagnosticLog = NullDiagnosticLog(),
    inheriting inherited: [String: String] = ProcessInfo.processInfo.environment
  ) {
    executable = GitExecutable(candidates: candidates)
    self.timeout = timeout
    self.diagnostics = diagnostics
    self.inherited = inherited
  }

  #if os(macOS)
    public static let defaultCandidates = [
      "/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git",
    ]
  #else
    /// Windows and Linux (#486): the `git` of the `PATH`, as a shell would find it, then where
    /// Git for Windows or the distribution installs it. Only absolute folders of the `PATH` are
    /// read: a relative one would find a `git` planted in whatever folder Git is run from.
    public static var defaultCandidates: [String] {
      candidates(path: pathVariable(in: ProcessInfo.processInfo.environment))
    }

    static func candidates(path: String?) -> [String] {
      #if os(Windows)
        let (separator, name) = (";", "git.exe")
        let fallbacks = [#"C:\Program Files\Git\cmd\git.exe"#]
        func isAbsolute(_ folder: String) -> Bool {
          let scalars = Array(folder.unicodeScalars)
          let drive = scalars.count >= 3 && scalars[1] == ":"
          return folder.hasPrefix(#"\\"#) || (drive && (scalars[2] == "\\" || scalars[2] == "/"))
        }
      #else
        let (separator, name) = (":", "git")
        let fallbacks = ["/usr/bin/git", "/usr/local/bin/git"]
        func isAbsolute(_ folder: String) -> Bool { folder.hasPrefix("/") }
      #endif
      var found: [String] = []
      for folder in (path ?? "").components(separatedBy: separator) {
        // A `Path` entry may be quoted on Windows: the quotes are not part of the folder.
        let folder = folder.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !folder.isEmpty, isAbsolute(folder) else { continue }
        let candidate = DirectorySnapshot.joined(folder, name)
        if !found.contains(candidate) { found.append(candidate) }
      }
      return found + fallbacks.filter { !found.contains($0) }
    }
  #endif

  /// `PATH`, which Windows spells `Path` and reads without regard to case.
  static func pathVariable(in environment: [String: String]) -> String? {
    #if os(Windows)
      environment.first { $0.key.uppercased() == "PATH" }?.value
    #else
      environment["PATH"]
    #endif
  }

  /// Passed before every command. `core.fsmonitor` names a program Git runs to learn what changed,
  /// and `core.hooksPath` a folder of programs it runs around some commands: both are read from a
  /// repository's own `.git/config`, which is how a hostile repository runs code in whoever
  /// inspects it. Hooks declared by name (`hook.<name>.command`) are not in that folder: no command
  /// run here fires one — reads take no optional lock — and a `status` disables them all the same.
  /// The user's global configuration is still read for everything else.
  public static let hardeningOptions = [
    "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
  ]

  /// Output kept from one command. A `status` of a repository of a hundred thousand files fits
  /// many times over; a command that writes more is reported as failed rather than cut, since a
  /// truncated `-z` listing would parse into a wrong one.
  static let outputByteLimit = 64 << 20

  /// Where `status` sits in `arguments`: the one command that reads the working tree, and so the
  /// one a repository's filter drivers and submodules could run code through.
  static func statusIndex(in arguments: [String]) -> Int? {
    switch arguments.first {
    case "status": return 0
    case "--no-optional-locks" where arguments.dropFirst().first == "status": return 1
    default: return nil
    }
  }

  public func run(_ arguments: [String], in directory: String) async throws -> GitCommandResult {
    let path = try await executable.resolve()
    var arguments = arguments
    var environment = Self.environment(inheriting: inherited)
    if let status = Self.statusIndex(in: arguments) {
      // Listed again before every `status`, never remembered: a checkout can change what an
      // included file says without any file the application could watch moving.
      guard let configuration = await repositoryConfiguration(in: directory, git: path) else {
        diagnostics.record(
          .git, .error, "git.filtersUnknown", ["repository": .path(RedactedPath(directory))])
        return GitCommandResult(
          exitCode: 128,
          errorOutput: String(
            localized: "git could not read this repository's configuration.", bundle: .module))
      }
      let neutralizations = configuration.neutralizations
      if !neutralizations.isEmpty {
        environment.merge(FilterConfiguration.environment(for: neutralizations)) { $1 }
        diagnostics.record(
          .git, .info, "git.filtersNeutralized",
          ["count": .count(neutralizations.count), "repository": .path(RedactedPath(directory))])
      }
      // An option, not `diff.ignoreSubmodules`: a repository's `submodule.<name>.ignore` would
      // override the configuration, and the Git run in a submodule reads that submodule's filters.
      arguments.insert("--ignore-submodules=dirty", at: status + 1)
    }
    let startedAt = ContinuousClock.now
    let result: BoundedProcessResult
    do {
      result = try await BoundedProcess.run(
        BoundedProcessRequest(
          executablePath: path,
          arguments: Self.hardeningOptions + arguments,
          environment: environment,
          workingDirectoryPath: directory,
          timeout: timeout,
          outputByteLimit: Self.outputByteLimit
        )
      )
    } catch BoundedProcessError.launchFailed(let code) {
      diagnostics.record(
        .git, .error, "git.launchFailed",
        ["verb": .token(Self.verb(of: arguments)), "errno": .code(code)])
      throw GitUnavailable.failedToStart(Self.launchFailure(code))
    }
    note(result, arguments: arguments, directory: directory, duration: .now - startedAt)

    if result.didTimeOut {
      return GitCommandResult(
        exitCode: -1,
        output: result.standardOutput,
        errorOutput: String(
          localized: "git did not answer within \(Int(timeout.components.seconds)) seconds.",
          bundle: .module)
      )
    }
    if result.outputTruncated {
      return GitCommandResult(
        exitCode: -1,
        errorOutput: String(localized: "git wrote more than can be read.", bundle: .module))
    }
    return GitCommandResult(
      exitCode: result.exitCode,
      output: result.standardOutput,
      errorOutput: String(decoding: result.standardError, as: UTF8.self)
    )
  }

  /// What the repository at `directory` configures that a `status` could run, or `nil` when Git
  /// could not list it. Listing runs nothing of the repository's: `git config` starts no filter,
  /// hook or monitor. It is given at most 10 s, so that a `status` never waits twice its own delay.
  private func repositoryConfiguration(in directory: String, git path: String) async
    -> FilterConfiguration?
  {
    let arguments = FilterConfiguration.arguments
    let startedAt = ContinuousClock.now
    guard
      let result = try? await BoundedProcess.run(
        BoundedProcessRequest(
          executablePath: path,
          arguments: Self.hardeningOptions + arguments,
          environment: Self.environment(inheriting: inherited),
          workingDirectoryPath: directory,
          timeout: min(timeout, .seconds(10)),
          outputByteLimit: Self.outputByteLimit
        )
      )
    else { return nil }
    note(result, arguments: arguments, directory: directory, duration: .now - startedAt)
    guard !result.didTimeOut, !result.outputTruncated else { return nil }
    // `--get-regexp` answers 1 when nothing matched: outside a repository, nothing to switch off.
    switch result.exitCode {
    case 0: return FilterConfiguration.parse(result.standardOutput)
    case 1 where result.standardOutput.isEmpty: return FilterConfiguration(entries: [])
    default: return nil
    }
  }

  /// The verb alone: every other argument may be a path, a branch name or a revision.
  static func verb(of arguments: [String]) -> DiagnosticToken {
    switch arguments.first {
    case "status": return DiagnosticToken("status")
    case "rev-parse": return DiagnosticToken("rev-parse")
    case "symbolic-ref": return DiagnosticToken("symbolic-ref")
    case "reflog": return DiagnosticToken("reflog")
    case "for-each-ref": return DiagnosticToken("for-each-ref")
    case "merge-base": return DiagnosticToken("merge-base")
    case "rev-list": return DiagnosticToken("rev-list")
    case "diff": return DiagnosticToken("diff")
    case "config": return DiagnosticToken("config")
    case "--no-optional-locks": return verb(of: Array(arguments.dropFirst()))
    default: return DiagnosticToken("other")
    }
  }

  /// Every command at `debug`: `git status` runs whenever a repository moves. A command that
  /// timed out or wrote too much is an error, with the repository it was run in, redacted.
  private func note(
    _ result: BoundedProcessResult, arguments: [String], directory: String, duration: Duration
  ) {
    let failed = result.didTimeOut || result.outputTruncated
    diagnostics.record(
      .git, failed ? .error : .debug, failed ? "git.commandFailed" : "git.command",
      [
        "verb": .token(Self.verb(of: arguments)),
        "code": .code(result.exitCode),
        "timedOut": .flag(result.didTimeOut),
        "truncated": .flag(result.outputTruncated),
        "duration": .duration(duration),
        "repository": .path(RedactedPath(directory)),
      ])
  }

  /// Why `git` could not be started: `errno` on the Mac and Linux, `GetLastError` on Windows.
  static func launchFailure(_ code: Int32) -> String {
    #if os(Windows)
      var buffer = [UInt16](repeating: 0, count: 512)
      let length = FormatMessageW(
        DWORD(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS), nil,
        DWORD(bitPattern: code), 0, &buffer, DWORD(buffer.count), nil)
      let message = String(decoding: buffer[0..<Int(length)], as: UTF16.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return message.isEmpty ? "\(code)" : message
    #else
      return String(cString: strerror(code))
    #endif
  }

  static func environment(
    inheriting inherited: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    #if os(Windows)
      // Windows reads its variables without regard to case, and Git for Windows needs more of
      // them than a Mac: where the system is (`SystemRoot`), and where the user's home and
      // temporary folders are, which `HOME` alone does not say there.
      let kept: Set<String> = [
        "HOME", "PATH", "PATHEXT", "SYSTEMROOT", "WINDIR", "SYSTEMDRIVE", "COMSPEC", "USERPROFILE",
        "HOMEDRIVE", "HOMEPATH", "APPDATA", "LOCALAPPDATA", "PROGRAMDATA", "TEMP", "TMP",
        "USERNAME", "SSH_AUTH_SOCK",
      ]
      var environment = inherited.filter { kept.contains($0.key.uppercased()) }
    #else
      let kept: Set<String> = ["HOME", "PATH", "USER", "LOGNAME", "TMPDIR", "SSH_AUTH_SOCK"]
      var environment = inherited.filter { kept.contains($0.key) }
      if environment["PATH"]?.isEmpty ?? true {
        environment["PATH"] = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
      }
    #endif
    // English, whatever the user's language: `RepositoryStatusIssue.classify` recognises a problem
    // by Git's own words, which it would not find translated.
    environment["LANG"] = "en_US.UTF-8"
    environment["LC_ALL"] = "en_US.UTF-8"
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["GIT_OPTIONAL_LOCKS"] = "0"
    environment["GIT_PAGER"] = "cat"
    // A partial clone fetches a missing object from its promisor remote, through the
    // `remote.<name>.uploadpack` or `core.sshCommand` of the repository's choosing: a `status`
    // detecting a rename, a `diff` between two commits, would run it. Without the object, Git
    // fails instead. A Git older than 2.45 ignores the variable.
    environment["GIT_NO_LAZY_FETCH"] = "1"
    return environment
  }
}

/// Finds a `git` that actually works, once.
///
/// On a Mac without the Command Line Tools, `/usr/bin/git` exists and is a stub whose only job is
/// to offer installing them — in a dialog, on top of whatever the user was doing. It is recognised
/// by asking `xcode-select` where the developer tools are, before it is ever run.
actor GitExecutable {
  private let candidates: [String]
  private var resolved: String?

  init(candidates: [String]) {
    self.candidates = candidates
  }

  /// Only a success is kept. A Git found missing is looked for again next time: the remedy is to
  /// install it, and "try again" must then work without relaunching the application.
  func resolve() async throws -> String {
    if let resolved { return resolved }
    let path = try await Self.locate(candidates).get()
    resolved = path
    return path
  }

  private static func locate(_ candidates: [String]) async -> Result<String, GitUnavailable> {
    var sawStub = false
    for candidate in candidates where isExecutable(candidate) {
      #if os(macOS)
        if candidate == "/usr/bin/git", await !developerToolsInstalled() {
          sawStub = true
          continue
        }
      #endif
      return .success(candidate)
    }
    return .failure(sawStub ? .commandLineToolsMissing : .notInstalled)
  }

  /// Windows has no execute permission: a file there runs by its extension.
  private static func isExecutable(_ path: String) -> Bool {
    #if os(Windows)
      var isDirectory: ObjCBool = false
      return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        && !isDirectory.boolValue
    #else
      return FileManager.default.isExecutableFile(atPath: path)
    #endif
  }

  #if os(macOS)
    /// `xcode-select -p` answers at once, from a file; five seconds is for a Mac under load. One
    /// that does not answer counts as no tools, and is asked again on the next look.
    private static func developerToolsInstalled() async -> Bool {
      let result = try? await BoundedProcess.run(
        BoundedProcessRequest(
          executablePath: "/usr/bin/xcode-select",
          arguments: ["-p"],
          environment: ProcessGitCommandRunner.environment(),
          timeout: .seconds(5),
          outputByteLimit: 4096
        )
      )
      return result?.termination == .exited(0)
    }
  #endif
}
