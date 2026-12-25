import Foundation
import VibeApplication
import VibeDomain
import VibeProcess

/// Everything a concrete CLI has to declare so it can be detected and launched.
///
/// Adding Claude Code (#6) or Codex (#5) means writing a specification and an argument
/// builder, never touching detection, caching, diagnostics or the views.
public struct CommandLineAgentSpecification: Sendable {
  public let binaryName: String
  public let candidateDirectories: [String]
  public let versionArguments: [String]
  public let versionTimeout: Duration
  /// Budget of the second chance given to a version probe that did not answer in time.
  ///
  /// A timeout is an absence of answer, not a diagnostic. At first launch the binary is not in
  /// the disk cache yet and the machine is still starting the application, so the usual budget
  /// can lapse on a CLI that is perfectly installed. The retry is wider because it is the one
  /// that has to conclude.
  public let versionRetryTimeout: Duration
  /// Optional command whose exit code hints at the sign in state. Never reads a token.
  public let authenticationArguments: [String]?
  /// Extra environment keys this CLI needs on top of the shared allow list.
  public let additionalEnvironmentKeys: Set<String>
  /// The keys that name the CLI's folder (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`). The login shell's
  /// value never replaces the one an extra account sets (#478), and is refused for the agent's
  /// own account when it names an extra account's folder: both would run in the same folder, the
  /// same account under two names (#599). Any other folder the shell names is kept.
  public let shellIgnoredEnvironmentKeys: Set<String>
  /// Where a user can read how to install or update this CLI.
  public let documentationURL: URL?
  /// The command a user types to sign in, shown by the authentication remediation.
  public var authenticationCommandLine: String?
  /// Reads the sign in state out of the authentication command's result.
  ///
  /// `nil` keeps the default, which is the exit code alone. A CLI that exits with `0` whether
  /// or not anybody is signed in has to say so in its own terms, and it is the provider — not
  /// the probe — that knows how to read that answer, and which parts of it to refuse to read.
  public let authenticationOutcome: (@Sendable (ProbeResult) -> Bool?)?
  /// Looked in after the `PATH`: a copy an application keeps for itself (#880).
  public let fallbackDirectories: [String]
  /// Other names the binary is installed under: WinGet leaves Codex the name of its archive's file
  /// where it may not make a link.
  public let alternateBinaryNames: [String]
  /// The package families of the agent's desktop application, which brings no command: said to the
  /// user who installed that one only.
  public let desktopPackageFamilies: [String]

  /// The first budget of a version probe, and its second. Wider on Windows (#880): a program of
  /// 400 MB is read whole by the antivirus the first time it runs.
  public static let defaultVersionTimeout: Duration = {
    #if os(Windows)
      .seconds(10)
    #else
      .seconds(5)
    #endif
  }()
  public static let defaultVersionRetryTimeout: Duration = {
    #if os(Windows)
      .seconds(30)
    #else
      .seconds(10)
    #endif
  }()

  public init(
    binaryName: String,
    candidateDirectories: [String] = CommandLineAgentSpecification.defaultCandidateDirectories,
    versionArguments: [String] = ["--version"],
    versionTimeout: Duration = CommandLineAgentSpecification.defaultVersionTimeout,
    versionRetryTimeout: Duration = CommandLineAgentSpecification.defaultVersionRetryTimeout,
    authenticationArguments: [String]? = nil,
    additionalEnvironmentKeys: Set<String> = [],
    shellIgnoredEnvironmentKeys: Set<String> = [],
    documentationURL: URL? = nil,
    authenticationCommandLine: String? = nil,
    authenticationOutcome: (@Sendable (ProbeResult) -> Bool?)? = nil,
    fallbackDirectories: [String] = CommandLineAgentSpecification.defaultFallbackDirectories,
    alternateBinaryNames: [String] = [],
    desktopPackageFamilies: [String] = []
  ) {
    self.fallbackDirectories = fallbackDirectories
    self.alternateBinaryNames = alternateBinaryNames
    self.desktopPackageFamilies = desktopPackageFamilies
    self.shellIgnoredEnvironmentKeys = shellIgnoredEnvironmentKeys
    self.authenticationOutcome = authenticationOutcome
    self.binaryName = binaryName
    self.candidateDirectories = candidateDirectories
    self.versionArguments = versionArguments
    self.versionTimeout = versionTimeout
    // A retry narrower than the first attempt would concede defeat faster than the attempt it
    // is meant to rescue.
    self.versionRetryTimeout = max(versionRetryTimeout, versionTimeout)
    self.authenticationArguments = authenticationArguments
    self.additionalEnvironmentKeys = additionalEnvironmentKeys
    self.documentationURL = documentationURL
    self.authenticationCommandLine = authenticationCommandLine
  }

  /// Where developer tools usually land on macOS, including version manager shims.
  /// The same specification, restricted to the given directories.
  ///
  /// Rebuilding a specification field by field is how a field added later gets silently dropped:
  /// the copy keeps compiling, falls back to the default, and whoever claimed to be exercising
  /// the real specification no longer is, without a single test failing.
  public func narrowed(toCandidateDirectories directories: [String]) -> Self {
    CommandLineAgentSpecification(
      binaryName: binaryName,
      candidateDirectories: directories,
      versionArguments: versionArguments,
      versionTimeout: versionTimeout,
      versionRetryTimeout: versionRetryTimeout,
      authenticationArguments: authenticationArguments,
      additionalEnvironmentKeys: additionalEnvironmentKeys,
      shellIgnoredEnvironmentKeys: shellIgnoredEnvironmentKeys,
      documentationURL: documentationURL,
      authenticationCommandLine: authenticationCommandLine,
      authenticationOutcome: authenticationOutcome,
      // Restricted to the given folders: no copy of the machine's answers in their place.
      fallbackDirectories: [],
      alternateBinaryNames: alternateBinaryNames,
      desktopPackageFamilies: desktopPackageFamilies
    )
  }

  public static let defaultCandidateDirectories: [String] = {
    #if os(Windows)
      windowsCandidateDirectories
    #elseif os(Linux)
      linuxCandidateDirectories
    #else
      macCandidateDirectories
    #endif
  }()

  static let macCandidateDirectories = [
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "~/.local/bin",
    "~/bin",
    "~/.bun/bin",
    "~/.deno/bin",
    "~/.cargo/bin",
    "~/.npm-global/bin",
    "~/.volta/bin",
    "~/.asdf/shims",
    "~/.local/share/mise/shims",
    "/usr/bin",
  ]

  /// The Mac's, Homebrew on Linux in its own prefix (#487). nvm keeps no fixed folder: the login
  /// shell finds what it installed, as on the Mac.
  static let linuxCandidateDirectories = [
    "/usr/local/bin",
    "~/.local/bin",
    "~/bin",
    "~/.bun/bin",
    "~/.deno/bin",
    "~/.cargo/bin",
    "~/.npm-global/bin",
    "~/.volta/bin",
    "~/.asdf/shims",
    "~/.local/share/mise/shims",
    "/home/linuxbrew/.linuxbrew/bin",
    "/usr/bin",
  ]

  /// Where Windows installs put a command (#487): npm's global folder first — `npm install -g`
  /// writes `claude.cmd` and `codex.cmd` there —, the native installer's `~\.local\bin`, then
  /// nvm-windows' link to the active node, node's own folder, Scoop, Volta and WinGet.
  static let windowsCandidateDirectories = [
    "%APPDATA%\\npm",
    "~\\.local\\bin",
    "~\\.bun\\bin",
    "~\\.deno\\bin",
    "~\\.cargo\\bin",
    "~\\.volta\\bin",
    "~\\scoop\\shims",
    "%NVM_SYMLINK%",
    "%ProgramFiles%\\nodejs",
    "%LOCALAPPDATA%\\Microsoft\\WinGet\\Links",
  ]

  /// Where the other installers of Windows put one (#880), looked in after the `PATH`, which they
  /// all change: this finds what it misses. Each installer's variable comes before the folder it
  /// takes by default. pnpm's gained a `bin` in its version 11; fnm keeps the default node behind
  /// an alias, and its `PATH` in the shells alone.
  static let windowsFallbackDirectories = [
    "%BUN_INSTALL%\\bin",
    "%VOLTA_HOME%\\bin",
    "%LOCALAPPDATA%\\Volta\\bin",
    "%SCOOP%\\shims",
    "%ProgramData%\\scoop\\shims",
    "%PNPM_HOME%\\bin",
    "%PNPM_HOME%",
    "%LOCALAPPDATA%\\pnpm\\bin",
    "%LOCALAPPDATA%\\pnpm",
    "%SystemDrive%\\nvm4w\\nodejs",
    "%FNM_DIR%\\aliases\\default",
    "%APPDATA%\\fnm\\aliases\\default",
    "~\\.fnm\\aliases\\default",
    "%LOCALAPPDATA%\\Yarn\\bin",
    "%LOCALAPPDATA%\\mise\\shims",
    "%ProgramFiles%\\WinGet\\Links",
    "%ProgramData%\\chocolatey\\bin",
  ]

  public static let defaultFallbackDirectories =
    HostPlatform.isWindows ? windowsFallbackDirectories : []
}

extension CommandLineAgentSpecification {
  /// The folders WinGet unpacks a package in, for the user and for the machine (#880). It adds one
  /// of them to the `PATH` in place of a link where it may make none — neither an administrator nor
  /// Developer Mode — and the package's folder ends with its source's name.
  static func winGetPackages(_ identifier: String) -> [String] {
    [
      "%LOCALAPPDATA%\\Microsoft\\WinGet\\Packages\\\(identifier)_*",
      "%ProgramFiles%\\WinGet\\Packages\\\(identifier)_*",
    ]
  }
}

/// Turns a launch request into the arguments of one specific CLI.
public protocol CommandLineAgentArgumentBuilder: Sendable {
  func arguments(
    for request: AgentLaunchRequest,
    promptDelivery: PromptDelivery,
    descriptor: AgentDescriptor
  ) throws -> [String]
}

/// A provider that detects a CLI, offers its models and builds launch plans for it.
public struct CommandLineAgentProvider: AgentProvider {
  public let descriptor: AgentDescriptor

  private let specification: CommandLineAgentSpecification
  private let availabilityProbe: AgentAvailabilityProbe
  private let argumentBuilder: any CommandLineAgentArgumentBuilder
  private let catalog: [AgentModel]
  private let environment: [String: String]
  private let shellEnvironment: (any ShellEnvironmentSource)?
  private let accountFolders: @Sendable () -> Set<String>

  public init(
    descriptor: AgentDescriptor,
    specification: CommandLineAgentSpecification,
    models: [AgentModel] = [],
    argumentBuilder: any CommandLineAgentArgumentBuilder,
    availabilityProbe: AgentAvailabilityProbe,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    shellEnvironment: (any ShellEnvironmentSource)? = nil,
    accountFolders: @escaping @Sendable () -> Set<String> = { [] }
  ) {
    self.accountFolders = accountFolders
    self.descriptor = descriptor
    self.specification = specification
    catalog = models
    self.argumentBuilder = argumentBuilder
    self.availabilityProbe = availabilityProbe
    self.environment = environment
    self.shellEnvironment = shellEnvironment
  }

  public func availability(forceRefresh: Bool) async -> AgentAvailability {
    await availabilityProbe.availability(forceRefresh: forceRefresh)
  }

  public func models() async -> [AgentModel] {
    catalog
  }

  public func launchPlan(for request: AgentLaunchRequest) async throws -> AgentLaunchPlan {
    let availability = await availability(forceRefresh: false)
    guard availability.isUsable, let installation = availability.installation else {
      throw AgentLaunchError.unavailable(availability.state)
    }
    // The agent runs the user's tools, so it needs the `PATH` of their shell, not the bare one an
    // application launched from the Finder inherits.
    let shell = await shellEnvironment?.environment() ?? [:]
    return try plan(for: request, installation: installation, shellEnvironment: shell)
  }

  /// The login shell's variables, less a folder it names that is not the agent's to take: see
  /// `shellIgnoredEnvironmentKeys`.
  private func shellKept(_ shell: [String: String]) -> [String: String] {
    let keys = specification.shellIgnoredEnvironmentKeys
    guard !keys.isEmpty else { return shell }
    let home = AgentHomeDirectory.home(in: environment)
    let claimed = accountFolders()
    return shell.filter { key, value in
      guard keys.contains(key) else { return true }
      if environment[key] != nil { return false }
      guard let folder = AgentAccount.resolvedDirectory(value, home: home) else { return true }
      return !claimed.contains(folder)
    }
  }

  /// Pure part of the launch: same installation, request and shell always yield the same plan.
  ///
  /// `shellEnvironment` wins over the inherited environment, and the request's own additions
  /// over both.
  public func plan(
    for request: AgentLaunchRequest,
    installation: AgentInstallation,
    shellEnvironment: [String: String] = [:]
  ) throws -> AgentLaunchPlan {
    try AgentLaunchValidation.validateWorkingDirectory(request.workingDirectoryPath)
    // Absolute, so that none can be read as an option of the CLI.
    try request.readableDirectoryPaths.forEach(AgentLaunchValidation.validateWorkingDirectory)
    try AgentLaunchValidation.validateModel(request.modelID, in: catalog, descriptor: descriptor)
    try AgentLaunchValidation.validateResume(request.resume, descriptor: descriptor)
    let delivery = try AgentLaunchValidation.promptDelivery(
      for: request.initialPrompt,
      descriptor: descriptor,
      executablePath: installation.executablePath
    )

    let arguments = try argumentBuilder.arguments(
      for: request,
      promptDelivery: delivery,
      descriptor: descriptor
    )

    return AgentLaunchPlan(
      providerID: descriptor.id,
      executablePath: installation.executablePath,
      arguments: arguments,
      environment: AgentEnvironmentPolicy.environment(
        base: environment.merging(shellKept(shellEnvironment)) { _, shell in shell },
        additionalKeys: specification.additionalEnvironmentKeys,
        overrides: request.additionalEnvironment
      ),
      workingDirectoryPath: request.workingDirectoryPath,
      promptDelivery: delivery,
      version: installation.version
    )
  }
}

/// Checks every provider must apply before building arguments.
public enum AgentLaunchValidation {
  public static func validateWorkingDirectory(_ path: String) throws {
    guard AgentPath.isAbsolute(path), path.count > 1 else {
      throw AgentLaunchError.invalidWorkingDirectory
    }
  }

  public static func validateModel(
    _ modelID: String?,
    in catalog: [AgentModel],
    descriptor: AgentDescriptor
  ) throws {
    guard let modelID else { return }
    guard descriptor.capabilities.supportsModelSelection else {
      throw AgentLaunchError.modelSelectionUnsupported
    }
    guard catalog.isEmpty || catalog.contains(where: { $0.id == modelID }) else {
      throw AgentLaunchError.unsupportedModel(modelID)
    }
  }

  public static func validateResume(
    _ resume: AgentResumeRequest,
    descriptor: AgentDescriptor
  ) throws {
    switch resume {
    case .none:
      return
    case .identifier(let identifier), .copy(let identifier):
      guard descriptor.capabilities.supportsResume else {
        throw AgentLaunchError.resumeUnsupported
      }
      guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw AgentLaunchError.missingResumeIdentifier
      }
    }
  }

  /// A long prompt moves to the standard input instead of being pushed into `argv`.
  ///
  /// - Parameter executablePath: the agent's program. A batch file — npm's `claude.cmd` — is given
  ///   what `cmd.exe` cannot pass on by typing it once the agent is ready (#505).
  public static func promptDelivery(
    for prompt: String?,
    descriptor: AgentDescriptor,
    executablePath: String? = nil
  ) throws -> PromptDelivery {
    guard let prompt, !prompt.isEmpty else { return .none }
    guard descriptor.capabilities.supportsInitialPrompt else {
      throw AgentLaunchError.initialPromptUnsupported
    }

    // Arguments reach `posix_spawn` as C strings, where a NUL ends the string: refused here, for
    // every prompt, rather than sent cut short.
    guard !prompt.unicodeScalars.contains("\u{0}") else {
      throw AgentLaunchError.promptContainsNullCharacter
    }
    let byteCount = prompt.utf8.count
    guard byteCount <= AgentPromptLimits.maximumByteLimit else {
      throw AgentLaunchError.promptTooLarge(
        byteCount: byteCount,
        limit: AgentPromptLimits.maximumByteLimit
      )
    }
    if let command = PromptDelivery.command(in: prompt) { return .typedOnceReady(command) }
    guard byteCount <= AgentPromptLimits.argumentByteLimit else { return .standardInput(prompt) }
    if let executablePath, BatchFileCommandLine.isBatchFile(executablePath),
      !BatchFileLaunch.passes(prompt)
    {
      return .typedMessageOnceReady(prompt)
    }
    return .argument
  }
}
