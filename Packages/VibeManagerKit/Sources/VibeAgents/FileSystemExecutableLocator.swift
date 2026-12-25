import Foundation
import VibeApplication
import VibeDomain

/// Inspects the file system, the inherited `PATH` and, as a last resort, a login shell.
///
/// An application launched from the Finder inherits the `PATH` of `launchd`, not the one the
/// user sees in their terminal, so relying on `PATH` alone hides most Homebrew and version
/// manager installations.
public struct FileSystemExecutableLocator: ExecutableLocator {
  private let fileSystem: any ExecutableFileSystem
  private let environment: [String: String]
  private let probe: (any ProcessProbe)?
  private let loginShellTimeout: Duration
  private let loginShellRetryTimeout: Duration
  /// The environment as it is now, from the one the application was started with.
  private let refreshed: @Sendable ([String: String]) -> [String: String]

  public init(
    fileSystem: any ExecutableFileSystem = DefaultExecutableFileSystem(),
    environment: [String: String] = ProcessInfo.processInfo.environment,
    probe: (any ProcessProbe)? = nil,
    loginShellTimeout: Duration = .seconds(3),
    loginShellRetryTimeout: Duration = .seconds(10),
    refreshed: @escaping @Sendable ([String: String]) -> [String: String] = {
      AgentSearchEnvironment.refreshed($0)
    }
  ) {
    self.refreshed = refreshed
    self.fileSystem = fileSystem
    self.environment = environment
    self.probe = probe
    self.loginShellTimeout = loginShellTimeout
    // A retry budget narrower than the first attempt would make the second one strictly less
    // likely to answer, which is the opposite of the point.
    self.loginShellRetryTimeout = max(loginShellRetryTimeout, loginShellTimeout)
  }

  public func locate(_ plan: ExecutableSearchPlan) async -> ExecutableLocation {
    await search(plan).location
  }

  public func isStillThere(_ path: String) -> Bool { fileSystem.fileExists(atPath: path) }

  public func search(_ plan: ExecutableSearchPlan) async -> ExecutableSearch {
    if let userDefinedPath = plan.userDefinedPath, !userDefinedPath.isEmpty {
      // Chosen or not, it would open a window instead of answering.
      guard !fileSystem.isStoreAlias(atPath: userDefinedPath) else {
        return ExecutableSearch(
          location: .notFound,
          skipped: [AgentSearchAttempt(path: userDefinedPath, reason: .storeAlias)])
      }
      let location = inspect(path: userDefinedPath, source: .userDefined)
      return ExecutableSearch(
        location: location,
        skipped: location == .notFound
          ? [AgentSearchAttempt(path: userDefinedPath, reason: .missing)] : [])
    }

    // Read again at each search: an agent installed while the application runs is found without
    // restarting it (#880).
    let environment = refreshed(environment)
    // A file that exists but cannot be run must not shadow a working installation further down
    // the search order: a leftover from a failed install would otherwise mask the real binary.
    // It is only reported when nothing else matches.
    var shadowed: ExecutableLocation?
    // A binary built for another architecture runs, but through Rosetta, and the first run after
    // every install or update pays for translating the whole of it: half a minute for a CLI of a
    // few hundred megabytes, which no version probe budget survives. A native build further down
    // the search order is what the user's own terminal would have run anyway on a clean `PATH`,
    // so it wins; the translated one is only kept for when nothing else runs.
    var translated: ExecutableLocation?
    var folders: [String] = []
    var skipped: [AgentSearchAttempt] = []

    func consider(path: String, source: AgentDetectionSource) -> ExecutableLocation? {
      guard !plan.excludedPaths.contains(path) else { return nil }
      guard !fileSystem.isStoreAlias(atPath: path) else {
        let attempt = AgentSearchAttempt(path: path, reason: .storeAlias)
        if !skipped.contains(attempt) { skipped.append(attempt) }
        return nil
      }
      let location = inspect(path: path, source: source)
      switch location {
      case .found(let resolved, _) where fileSystem.needsTranslation(atPath: resolved):
        translated = translated ?? location
        return nil
      case .found:
        return location
      case .notExecutable:
        shadowed = shadowed ?? location
        return nil
      case .notFound, .timedOut:
        return nil
      }
    }

    func look(
      in directories: [String], for names: [String], source: AgentDetectionSource
    ) -> ExecutableLocation? {
      for directory in directories {
        if !folders.contains(directory) { folders.append(directory) }
        for name in names {
          let path = AgentPath.joined(directory, name)
          guard fileSystem.fileExists(atPath: path) || fileSystem.isStoreAlias(atPath: path)
          else { continue }
          if let location = consider(path: path, source: source) { return location }
        }
      }
      return nil
    }

    func result(_ location: ExecutableLocation) -> ExecutableSearch {
      ExecutableSearch(location: location, folders: folders, skipped: skipped)
    }

    let names = Self.fileNames(of: plan.binaryName, environment: environment)
    let alternates = plan.alternateBinaryNames.flatMap {
      Self.fileNames(of: $0, environment: environment)
    }
    let candidates = plan.candidateDirectories.flatMap { expand($0, in: environment) }
    let searchPath = (Self.value(of: "PATH", in: environment) ?? "")
      .split(separator: AgentPath.searchPathSeparator)
      .flatMap { entry -> [String] in
        let folders = expand(String(entry), in: environment)
        // A `%` that is part of the folder's name, not a variable's.
        return folders.isEmpty && AgentPath.isAbsolute(String(entry)) ? [String(entry)] : folders
      }

    // What the user put in their `PATH`, under whatever name, comes before a copy they did not.
    for names in [names, alternates] where !names.isEmpty {
      if let location = look(in: candidates, for: names, source: .candidateDirectory)
        ?? look(in: searchPath, for: names, source: .processPath)
      {
        return result(location)
      }
    }
    let fallbacks = plan.fallbackDirectories.flatMap { expand($0, in: environment) }
    if let location = look(in: fallbacks, for: names + alternates, source: .candidateDirectory) {
      return result(location)
    }

    guard plan.allowsLoginShellFallback else {
      return result(translated ?? shadowed ?? .notFound)
    }

    switch await loginShellPath(for: plan.binaryName) {
    case .path(let path):
      return result(
        consider(path: path, source: .loginShell) ?? translated ?? shadowed ?? .notFound)
    case .noAnswer:
      // A file found earlier, even a non executable one, says more than a silent shell.
      return result(translated ?? shadowed ?? .timedOut)
    case .unavailable:
      return result(translated ?? shadowed ?? .notFound)
    }
  }

  private func inspect(path: String, source: AgentDetectionSource) -> ExecutableLocation {
    // Keep the stable path we discovered instead of replacing it with a symlink's current
    // target. Self-updating CLIs such as Claude Code repoint `~/.local/bin/claude` and remove the
    // old version while Polyvibe is still running. Caching the versioned target would then
    // make the next restart try to launch a file that no longer exists.
    //
    // FileManager and FileHandle follow symlinks for all three checks, so the target is still
    // what gets inspected while the path stored in the launch plan remains update-safe.
    guard fileSystem.fileExists(atPath: path) else { return .notFound }
    guard fileSystem.isExecutableFile(atPath: path) else {
      return .notExecutable(path: path, source: source)
    }
    return .found(path: path, source: source)
  }

  /// Asks the user's login shell where the binary lives, without running the binary itself.
  /// What asking the login shell produced.
  ///
  /// `noAnswer` is kept apart from `unavailable`: a shell that exits non zero has looked and not
  /// found the binary, while a shell that never answers has not looked yet.
  private enum LoginShellOutcome {
    case path(String)
    case noAnswer
    case unavailable
  }

  private func loginShellPath(for binaryName: String) async -> LoginShellOutcome {
    #if os(Windows)
      // No login shell there: the user's `PATH` is in the registry, and the search above has
      // already been through it (#487, #880).
      return .unavailable
    #else
      return await askLoginShell(for: binaryName)
    #endif
  }

  private func askLoginShell(for binaryName: String) async -> LoginShellOutcome {
    guard probe != nil else { return .unavailable }

    let shell = environment["SHELL"] ?? AgentPath.defaultLoginShell
    guard fileSystem.isExecutableFile(atPath: shell) else { return .unavailable }

    var result = await ask(shell: shell, for: binaryName, timeout: loginShellTimeout)
    if result?.didTimeOut == true {
      // Same reasoning as the version probe: a login shell still sourcing a heavy configuration
      // has said nothing about the installation. The second attempt runs on a wider budget, and
      // on a shell whose start up the first one has just warmed up.
      result = await ask(shell: shell, for: binaryName, timeout: loginShellRetryTimeout)
    }

    guard let result else { return .unavailable }
    guard !result.didTimeOut else { return .noAnswer }
    guard result.exitCode == 0 else { return .unavailable }

    let path =
      result.standardOutput
      .split(separator: "\n")
      .last
      .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    guard AgentPath.isAbsolute(path) else { return .unavailable }
    return .path(path)
  }

  private func ask(shell: String, for binaryName: String, timeout: Duration) async -> ProbeResult? {
    try? await probe?.run(
      executablePath: shell,
      arguments: ["-l", "-c", "command -v -- \(shellQuoted(binaryName))"],
      environment: AgentEnvironmentPolicy.environment(base: environment),
      workingDirectoryPath: nil,
      timeout: timeout
    )
  }

  /// The folders a candidate names, its `~` and, on Windows, its `%VARIABLE%` replaced; none when
  /// it names a variable the environment does not have, which would otherwise read as a relative
  /// folder. A last component that ends with `*` stands for every folder whose name starts so, the
  /// newest first; the pattern itself when there is none, for the user to read where it looked.
  private func expand(_ directory: String, in environment: [String: String]) -> [String] {
    guard let folder = expandVariables(of: directory, in: environment) else { return [] }
    guard folder.hasSuffix("*") else { return [folder] }
    let separator: Character = HostPlatform.isWindows ? "\\" : "/"
    guard let end = folder.lastIndex(of: separator) else { return [] }
    let parent = String(folder[..<end])
    let prefix = folder[folder.index(after: end)...].dropLast().lowercased()
    let matches = fileSystem.folders(in: parent)
      // A folder being unpacked is hidden: `.staging-…`.
      .filter { !$0.hasPrefix(".") && $0.lowercased().hasPrefix(prefix) }
    return matches.isEmpty ? [folder] : matches.map { AgentPath.joined(parent, $0) }
  }

  private func expandVariables(of directory: String, in environment: [String: String]) -> String? {
    #if os(Windows)
      guard var expanded = AgentSearchEnvironment.expanded(directory, in: environment)
      else { return nil }
      if expanded.hasPrefix("~") {
        expanded = AgentHomeDirectory.home(in: environment) + expanded.dropFirst()
      }
      // One separator throughout: `cmd.exe` is given the path of a batch file whole.
      expanded = expanded.replacingOccurrences(of: "/", with: "\\")
      return expanded.isEmpty ? nil : expanded
    #else
      guard directory.hasPrefix("~") else { return directory }
      let home = environment["HOME"] ?? NSHomeDirectory()
      return home + directory.dropFirst()
    #endif
  }

  /// A variable of the environment. Windows ignores the case of their names: `Path` is `PATH`.
  static func value(of name: String, in environment: [String: String]) -> String? {
    #if os(Windows)
      AgentSearchEnvironment.value(of: name, in: environment)
    #else
      environment[name]
    #endif
  }

  /// The extensions Windows runs a file by, as `PATHEXT` orders them, among those this application
  /// knows how to start: a program, or a batch file through `cmd.exe` (#487). npm installs
  /// `claude.cmd` beside an extensionless shell script and a PowerShell one, which are not run.
  static let launchableExtensions: Set<String> = [".com", ".exe", ".bat", ".cmd"]

  /// The names a binary is looked for under: itself on the Mac and Linux; on Windows, itself with
  /// each extension of `PATHEXT` that this application can start, in that order.
  static func fileNames(of binaryName: String, environment: [String: String]) -> [String] {
    #if os(Windows)
      let lowered = binaryName.lowercased()
      if launchableExtensions.contains(where: { lowered.hasSuffix($0) }) { return [binaryName] }
      let listed = (value(of: "PATHEXT", in: environment) ?? ".COM;.EXE;.BAT;.CMD")
        .split(separator: ";").map { $0.lowercased() }
        .filter { launchableExtensions.contains($0) }
      var seen: Set<String> = []
      return (listed.isEmpty ? [".exe", ".cmd"] : listed)
        .filter { seen.insert($0).inserted }
        .map { binaryName + $0 }
    #else
      [binaryName]
    #endif
  }

  private func shellQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}

public protocol ExecutableFileSystem: Sendable {
  func fileExists(atPath path: String) -> Bool
  func isExecutableFile(atPath path: String) -> Bool
  /// Whether this Mac can only run the file through Rosetta. `false` whenever that is not
  /// established — a script, an unreadable file, a format this does not recognise.
  func needsTranslation(atPath path: String) -> Bool
  /// Whether the file is an execution alias of the Microsoft Store: an empty file of
  /// `WindowsApps` that starts an application, its window in place of a command's answer (#880).
  func isStoreAlias(atPath path: String) -> Bool
  /// The names of the folders in `directory`, the last modified first.
  func folders(in directory: String) -> [String]
}

extension ExecutableFileSystem {
  public func isStoreAlias(atPath path: String) -> Bool { false }
  public func folders(in directory: String) -> [String] { [] }
}

public struct DefaultExecutableFileSystem: ExecutableFileSystem {
  public init() {}

  public func fileExists(atPath path: String) -> Bool {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
    return exists && !isDirectory.boolValue
  }

  public func isExecutableFile(atPath path: String) -> Bool {
    #if os(Windows)
      // Windows runs a file by its extension, not by a permission (#487).
      let lowered = path.lowercased()
      return fileExists(atPath: path)
        && FileSystemExecutableLocator.launchableExtensions.contains { lowered.hasSuffix($0) }
    #else
      FileManager.default.isExecutableFile(atPath: path)
    #endif
  }

  public func isStoreAlias(atPath path: String) -> Bool {
    #if os(Windows)
      WindowsRegistry.isStoreAlias(path)
    #else
      false
    #endif
  }

  public func folders(in directory: String) -> [String] {
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: URL(fileURLWithPath: directory, isDirectory: true),
        includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey])) ?? []
    return entries.compactMap { entry -> (name: String, modified: Date)? in
      let values = try? entry.resourceValues(forKeys: [
        .isDirectoryKey, .contentModificationDateKey,
      ])
      guard values?.isDirectory == true else { return nil }
      return (entry.lastPathComponent, values?.contentModificationDate ?? .distantPast)
    }
    .sorted { ($0.modified, $0.name) > ($1.modified, $1.name) }
    .map(\.name)
  }

  public func needsTranslation(atPath path: String) -> Bool {
    #if arch(arm64)
      guard let handle = FileHandle(forReadingAtPath: path) else { return false }
      defer { try? handle.close() }
      // The largest header read below: a fat header and a few dozen 32 byte slice entries.
      guard let header = try? handle.read(upToCount: 4096) else { return false }
      guard let architectures = MachOArchitectures(header: header) else { return false }
      return !architectures.cpuTypes.contains(MachOArchitectures.arm64)
    #else
      return false
    #endif
  }
}

/// The CPU types a Mach-O file carries, read from its header alone.
struct MachOArchitectures: Equatable {
  static let arm64: UInt32 = 0x0100_000C
  static let x86: UInt32 = 0x0100_0007

  let cpuTypes: [UInt32]

  /// `nil` for anything that is not a Mach-O executable this can read.
  init?(header: Data) {
    let bytes = [UInt8](header)
    func bigEndian(_ offset: Int) -> UInt32? {
      guard offset + 4 <= bytes.count else { return nil }
      return bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    func littleEndian(_ offset: Int) -> UInt32? {
      bigEndian(offset).map(\.byteSwapped)
    }

    switch bigEndian(0) {
    case 0xCFFA_EDFE, 0xCEFA_EDFE:
      // A thin 64 or 32 bit Mach-O, written little endian as every Mac binary is.
      guard let cpuType = littleEndian(4) else { return nil }
      cpuTypes = [cpuType]
    case 0xCAFE_BABE, 0xCAFE_BABF:
      // A universal binary, whose headers are big endian. Java class files share this magic;
      // their version fields read as an absurd slice count, which is what the bound turns away.
      let entrySize = bigEndian(0) == 0xCAFE_BABE ? 20 : 32
      guard let count = bigEndian(4), (1...32).contains(count) else { return nil }
      var types: [UInt32] = []
      for index in 0..<Int(count) {
        guard let cpuType = bigEndian(8 + index * entrySize) else { return nil }
        types.append(cpuType)
      }
      cpuTypes = types
    default:
      return nil
    }
  }
}
