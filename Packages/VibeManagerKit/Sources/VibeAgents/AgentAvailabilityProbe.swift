import Foundation
import VibeApplication
import VibeDomain

/// Detects one agent CLI, caches the result and never lets a slow binary block a caller.
///
/// Concurrent callers share a single in flight detection instead of spawning one process each.
public actor AgentAvailabilityProbe {
  private let descriptor: AgentDescriptor
  private let specification: CommandLineAgentSpecification
  private let locator: any ExecutableLocator
  private let probe: any ProcessProbe
  private let environment: [String: String]
  private let timeToLive: Duration
  private let now: @Sendable () -> Date
  private let diagnostics: any DiagnosticLog
  /// Asked for its `PATH` when the binary did not answer with the inherited one: outside the Mac,
  /// `codex` is a node script that a version manager's node runs (#880).
  private let shellEnvironment: (any ShellEnvironmentSource)?
  /// The program the user chose, read at each detection.
  private let chosenPath: @Sendable () -> String?
  /// Whether a binary that fails lets the search go on to the next one of its name: by default
  /// everywhere but on the Mac, which keeps to the first.
  private let triesOtherCopies: Bool

  private var cached: AgentAvailability?
  private var cachedAt: Date?
  private var inFlight: Task<AgentAvailability, Never>?
  private var userDefinedPath: String?
  /// Bumped by every invalidation, so a detection started earlier cannot publish its result.
  private var generation: UInt64 = 0

  public init(
    descriptor: AgentDescriptor,
    specification: CommandLineAgentSpecification,
    locator: any ExecutableLocator,
    probe: any ProcessProbe,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    timeToLive: Duration = .seconds(20),
    now: @escaping @Sendable () -> Date = Date.init,
    diagnostics: any DiagnosticLog = NullDiagnosticLog(),
    shellEnvironment: (any ShellEnvironmentSource)? = nil,
    chosenPath: @escaping @Sendable () -> String? = { nil },
    triesOtherCopies: Bool? = nil
  ) {
    self.shellEnvironment = shellEnvironment
    self.chosenPath = chosenPath
    self.triesOtherCopies = triesOtherCopies ?? !HostPlatform.isMac
    self.diagnostics = diagnostics
    self.descriptor = descriptor
    self.specification = specification
    self.locator = locator
    self.probe = probe
    self.environment = environment
    self.timeToLive = timeToLive
    self.now = now
  }

  public func setUserDefinedPath(_ path: String?) {
    userDefinedPath = path
    invalidate()
  }

  public func invalidate() {
    cached = nil
    cachedAt = nil
    // Any detection started before this point describes a configuration that no longer
    // applies, so its result must not repopulate the cache when it lands.
    generation &+= 1
    inFlight?.cancel()
    inFlight = nil
  }

  public func availability(forceRefresh: Bool) async -> AgentAvailability {
    if forceRefresh {
      // A forced refresh supersedes the detection in flight. Letting both run would leave the
      // cache to whichever finishes last, so a slow probe started before the user installed the
      // agent could overwrite the fresh result that found it.
      invalidate()
    }
    // Codex's desktop application keeps its copy in a folder named after the build: its update
    // leaves an agent found ready at a path that is gone (#880).
    if triesOtherCopies, let path = cached?.installation?.executablePath,
      !locator.isStillThere(path)
    {
      invalidate()
    }

    while true {
      if let cached, let cachedAt, !isExpired(cachedAt, for: cached.state) {
        return cached
      }

      let startedGeneration = generation
      if let inFlight {
        let availability = await inFlight.value
        // An invalidation while waiting means this result describes a configuration that no
        // longer applies — including the cancellation it caused, which is not a real failure.
        guard startedGeneration == generation else { continue }
        return availability
      }

      let path = userDefinedPath ?? chosenPath()
      let task = Task {
        [
          specification, locator, probe, environment, descriptor, now, shellEnvironment,
          triesOtherCopies
        ] in
        await Self.detect(
          descriptor: descriptor,
          specification: specification,
          locator: locator,
          probe: probe,
          environment: environment,
          userDefinedPath: path,
          shellEnvironment: shellEnvironment,
          triesOtherCopies: triesOtherCopies,
          now: now
        )
      }
      inFlight = task
      let detectionStartedAt = ContinuousClock.now
      let availability = await task.value

      // The actor can be re-entered while the detection runs: only the task that still
      // represents the current configuration is allowed to publish its result.
      guard startedGeneration == generation else { continue }
      inFlight = nil
      cached = availability
      cachedAt = now()
      note(availability, duration: .now - detectionStartedAt, forced: forceRefresh)
      return availability
    }
  }

  /// The verdict, where the binary was found and its version: never its path, which the export
  /// gives redacted.
  private func note(_ availability: AgentAvailability, duration: Duration, forced: Bool) {
    var fields: [(name: StaticString, value: DiagnosticValue)] = [
      ("provider", .token(descriptor.id.diagnosticToken)),
      ("state", .token(availability.state.diagnosticToken)),
      ("duration", .duration(duration)),
      ("forced", .flag(forced)),
    ]
    if let installation = availability.installation {
      fields.append(("source", .token(installation.source.diagnosticToken)))
      if let version = installation.version.flatMap({ DiagnosticVersion("\($0)") }) {
        fields.append(("version", .version(version)))
      }
    }
    let level: DiagnosticLevel = availability.state.isUsable ? .info : .notice
    diagnostics.record(DiagnosticEvent(.agentProbe, level, "agentProbe.detected", fields: fields))
    guard let search = availability.diagnostic.search else { return }
    for attempt in search.attempts {
      var fields: [(name: StaticString, value: DiagnosticValue)] = [
        ("provider", .token(descriptor.id.diagnosticToken)),
        ("reason", .token(attempt.reason.diagnosticToken)),
        ("path", .path(RedactedPath(attempt.path))),
      ]
      switch attempt.reason {
      case .refused(let code?), .exited(let code, _): fields.append(("code", .code(code)))
      case .missing, .storeAlias, .notExecutable, .timedOut, .refused(nil): break
      }
      diagnostics.record(
        DiagnosticEvent(.agentProbe, .notice, "agentProbe.notUsed", fields: fields))
    }
    guard !availability.isUsable else { return }
    diagnostics.record(
      DiagnosticEvent(
        .agentProbe, .notice, "agentProbe.searched",
        fields: [
          ("provider", .token(descriptor.id.diagnosticToken)),
          ("folders", .count(search.folders.count)),
        ] + search.hints.map { ("hint", .token($0.diagnosticToken)) }))
  }

  /// An agent found ready stays ready for the whole session; anything else is re-detected.
  ///
  /// A CLI does not uninstall itself while the application runs, so probing a working agent
  /// again costs two processes and buys nothing. Every other state is either an absence of
  /// answer or a problem whose remediation the user was just asked to go and perform in a
  /// terminal — installing, updating, signing in — so it is exactly the state that must not
  /// survive their coming back. The short time to live only keeps a window that redraws, or a
  /// sheet opened twice in a row, from spawning a process each time.
  private func isExpired(_ date: Date, for state: AgentAvailabilityState) -> Bool {
    guard state != .available else { return false }
    return now().timeIntervalSince(date) >= timeToLive.seconds
  }

  /// The copies of one binary tried before giving up: each may take a process to fail.
  private static let maximumCopies = 5

  private static func detect(
    descriptor: AgentDescriptor,
    specification: CommandLineAgentSpecification,
    locator: any ExecutableLocator,
    probe: any ProcessProbe,
    environment inherited: [String: String],
    userDefinedPath: String?,
    shellEnvironment: (any ShellEnvironmentSource)?,
    triesOtherCopies: Bool,
    now: @Sendable () -> Date
  ) async -> AgentAvailability {
    let environment = AgentSearchEnvironment.refreshed(inherited)
    var searchPlan = ExecutableSearchPlan(
      binaryName: specification.binaryName,
      candidateDirectories: specification.candidateDirectories,
      userDefinedPath: userDefinedPath,
      allowsLoginShellFallback: true,
      fallbackDirectories: specification.fallbackDirectories,
      alternateBinaryNames: specification.alternateBinaryNames
    )
    var trail = AgentSearchTrail()
    var failed: AgentAvailability?

    func concluded(_ availability: AgentAvailability) -> AgentAvailability {
      var availability = availability
      if availability.state == .notFound {
        trail.hints = AgentSearchHints.hints(for: specification, environment: environment)
      }
      availability.diagnostic.search = trail
      return availability
    }

    while true {
      let search = await locator.search(searchPlan)
      trail.folders += search.folders.filter { !trail.folders.contains($0) }
      trail.attempts += search.skipped.filter { !trail.attempts.contains($0) }

      guard case .found(let path, let source) = search.location else {
        // A copy that failed says more than the absence of another one.
        if let failed { return concluded(failed) }
        if case .notExecutable(let path, _) = search.location {
          trail.attempts.append(AgentSearchAttempt(path: path, reason: .notExecutable))
        }
        return concluded(
          unlocated(
            search.location, descriptor: descriptor, specification: specification, now: now))
      }
      if searchPlan.excludedPaths.contains(path), let failed { return concluded(failed) }

      var (availability, failure) = await versionState(
        descriptor: descriptor, specification: specification, probe: probe,
        environment: environment, path: path, source: source, now: now)
      if failure?.isAnswer == true, let shellEnvironment,
        let shellPath = await shellEnvironment.environment()?["PATH"],
        shellPath != environment["PATH"]
      {
        // The launch gets the shell's `PATH`: the question is asked the way the agent will run.
        (availability, failure) = await versionState(
          descriptor: descriptor, specification: specification, probe: probe,
          environment: environment.merging(["PATH": shellPath]) { $1 }, path: path,
          source: source, now: now)
      }
      guard let failure else { return concluded(availability) }
      trail.attempts.append(AgentSearchAttempt(path: path, reason: failure))
      failed = failed ?? availability
      searchPlan.excludedPaths.insert(path)
      // A silence is not a failure, and has already taken both budgets; the user's own choice is
      // never second-guessed.
      guard triesOtherCopies, failure.isAnswer, userDefinedPath == nil,
        searchPlan.excludedPaths.count < maximumCopies
      else { return concluded(failed ?? availability) }
    }
  }

  /// What is said of a search that found no file to run.
  private static func unlocated(
    _ location: ExecutableLocation,
    descriptor: AgentDescriptor,
    specification: CommandLineAgentSpecification,
    now: @Sendable () -> Date
  ) -> AgentAvailability {
    let hints = AgentRemediationHints(specification: specification)
    switch location {
    case .found, .notFound:
      return AgentDiagnosticFactory.availability(
        descriptor: descriptor,
        state: .notFound,
        installation: nil,
        detail: "No \(specification.binaryName) executable was found.",
        at: now(),
        hints: hints
      )
    case .timedOut:
      // The search itself never completed, so nothing here says the agent is missing.
      return AgentDiagnosticFactory.availability(
        descriptor: descriptor,
        state: .probeFailed(reason: .timedOut),
        installation: nil,
        detail:
          "The login shell did not say where \(specification.binaryName) is, twice.",
        at: now(),
        hints: hints
      )
    case .notExecutable(let path, let source):
      return AgentDiagnosticFactory.availability(
        descriptor: descriptor,
        state: .notExecutable,
        installation: located(path: path, source: source, now: now),
        detail: "The file exists but is not executable.",
        at: now(),
        hints: hints
      )
    }
  }

  /// The state of a binary found, and why it cannot be used when it did not answer.
  private static func versionState(
    descriptor: AgentDescriptor,
    specification: CommandLineAgentSpecification,
    probe: any ProcessProbe,
    environment: [String: String],
    path: String,
    source: AgentDetectionSource,
    now: @Sendable () -> Date
  ) async -> (AgentAvailability, AgentSearchAttempt.Reason?) {
    let hints = AgentRemediationHints(specification: specification)
    var outcome = await versionProbeOutcome(
      specification: specification,
      probe: probe,
      environment: environment,
      path: path,
      timeout: specification.versionTimeout
    )
    if case .timedOut = outcome {
      // A timeout is not an answer, so it is not a verdict either. The second attempt runs on a
      // wider budget and against a binary the first one has just warmed up; only its silence
      // says anything about the installation.
      outcome = await versionProbeOutcome(
        specification: specification,
        probe: probe,
        environment: environment,
        path: path,
        timeout: specification.versionRetryTimeout
      )
    }

    let result: ProbeResult
    switch outcome {
    case .answered(let answer):
      result = answer
    case .timedOut:
      return (
        AgentDiagnosticFactory.availability(
          descriptor: descriptor,
          state: .probeFailed(reason: .timedOut),
          // The path is kept: an export of a failing probe is useless without it.
          installation: located(path: path, source: source, now: now),
          detail: "\(specification.binaryName) did not answer --version in time, twice.",
          at: now(),
          hints: hints
        ), .timedOut
      )
    case .cancelled:
      // Never displayed in practice, and deliberately so: the only thing that cancels a
      // detection is `invalidate()`, which bumps the generation that `availability(forceRefresh:)`
      // checks before publishing, so this value is discarded and the caller is probed again.
      // It stays a state of its own because the alternative is dressing a cancellation up as a
      // failure the user would be asked to act on.
      return (
        AgentDiagnosticFactory.availability(
          descriptor: descriptor,
          state: .probeFailed(reason: .cancelled),
          installation: located(path: path, source: source, now: now),
          detail: nil,
          at: now(),
          hints: hints
        ), nil
      )
    case .notStarted(let code):
      return (
        AgentDiagnosticFactory.availability(
          descriptor: descriptor,
          state: .probeFailed(reason: .failed(exitCode: -1)),
          installation: located(path: path, source: source, now: now),
          detail: "The executable could not be started.",
          at: now(),
          hints: hints
        ), .refused(code: code)
      )
    }

    guard result.exitCode == 0 else {
      return (
        AgentDiagnosticFactory.availability(
          descriptor: descriptor,
          state: .probeFailed(reason: .failed(exitCode: result.exitCode)),
          installation: located(path: path, source: source, now: now),
          detail: "Version probe exited with code \(result.exitCode).",
          at: now(),
          hints: hints
        ), .exited(code: result.exitCode, message: firstLine(of: result))
      )
    }

    // Standard error often carries unrelated warnings, so it is only a fallback.
    let output = result.standardOutput.isEmpty ? result.combinedOutput : result.standardOutput
    // An unreadable version never disables the agent: CLIs do change their output format.
    let version = AgentVersion(parsing: output, anchor: specification.binaryName)
    let installation = AgentInstallation(
      executablePath: path,
      version: version,
      rawVersionOutput: output.isEmpty ? nil : output,
      source: source,
      detectedAt: now()
    )

    if let minimum = descriptor.minimumVersion, let version, version < minimum {
      return (
        AgentDiagnosticFactory.availability(
          descriptor: descriptor,
          state: .outdated(found: version, required: minimum),
          installation: installation,
          detail: nil,
          at: now(),
          hints: hints
        ), nil
      )
    }

    var detail = version == nil ? "The reported version could not be parsed." : nil
    let authentication = await authenticationState(
      specification: specification,
      probe: probe,
      environment: environment,
      path: path
    )
    if case .answered(false) = authentication {
      return (
        AgentDiagnosticFactory.availability(
          descriptor: descriptor,
          state: .unauthenticated,
          installation: installation,
          detail: detail,
          at: now(),
          hints: hints
        ), nil
      )
    }

    if case .unanswered = authentication {
      // Silence is still not a verdict, so the agent stays usable; but the diagnostic must say
      // the sign in state is unknown rather than let an export read as a clean bill of health.
      detail = [detail, "The sign in check did not answer in time, twice."]
        .compactMap { $0 }
        .joined(separator: "\n")
    }

    return (
      AgentDiagnosticFactory.availability(
        descriptor: descriptor,
        state: .available,
        installation: installation,
        detail: detail,
        at: now(),
        hints: hints
      ), nil
    )
  }

  /// What one attempt at reading the version produced.
  ///
  /// Only `timedOut` is worth another attempt: an exit code, a refusal to start and a
  /// cancellation are all answers, and repeating them would only double the wait.
  private enum VersionProbeOutcome {
    case answered(ProbeResult)
    case timedOut
    case cancelled
    case notStarted(code: Int32?)
  }

  /// What a program that failed said first, short enough for one line of the window.
  private static func firstLine(of result: ProbeResult) -> String? {
    let output = result.standardError.isEmpty ? result.standardOutput : result.standardError
    return output.split(whereSeparator: \.isNewline).lazy
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
      .map { String($0.prefix(200)) }
  }

  private static func versionProbeOutcome(
    specification: CommandLineAgentSpecification,
    probe: any ProcessProbe,
    environment: [String: String],
    path: String,
    timeout: Duration
  ) async -> VersionProbeOutcome {
    do {
      let result = try await probe.run(
        executablePath: path,
        arguments: specification.versionArguments,
        environment: AgentEnvironmentPolicy.environment(
          base: environment,
          additionalKeys: specification.additionalEnvironmentKeys
        ),
        workingDirectoryPath: nil,
        timeout: timeout
      )
      return result.didTimeOut ? .timedOut : .answered(result)
    } catch is CancellationError, ProbeError.cancelled {
      return .cancelled
    } catch ProbeError.launchRefused(let code) {
      return .notStarted(code: code)
    } catch {
      return .notStarted(code: nil)
    }
  }

  /// A located but unusable binary, so a failing diagnostic still says where it is.
  private static func located(
    path: String,
    source: AgentDetectionSource,
    now: @Sendable () -> Date
  ) -> AgentInstallation {
    AgentInstallation(executablePath: path, version: nil, source: source, detectedAt: now())
  }

  /// What asking the agent whether it is signed in produced.
  ///
  /// `answered(nil)` is a command that ran and stayed inconclusive; `unanswered` is a command
  /// that never came back. Neither blocks a launch, but only the second is worth reporting.
  private enum AuthenticationOutcome {
    case notDeclared
    case answered(Bool?)
    case unanswered
  }

  /// Best effort only: anything but an explicit "not signed in" lets the agent through.
  ///
  /// No token, credential file or keychain item is ever read; only the exit code of the
  /// command the provider declares is considered.
  private static func authenticationState(
    specification: CommandLineAgentSpecification,
    probe: any ProcessProbe,
    environment: [String: String],
    path: String
  ) async -> AuthenticationOutcome {
    guard let arguments = specification.authenticationArguments else { return .notDeclared }

    var result = await authenticationProbeResult(
      specification: specification,
      probe: probe,
      environment: environment,
      path: path,
      arguments: arguments,
      timeout: specification.versionTimeout
    )
    if result?.didTimeOut == true {
      // This command runs on the same binary as the version probe, on the same cold start; if
      // that one needed the wider budget, this one needs it too. Without the retry, a genuinely
      // signed out agent is announced ready and the user meets the failure in the terminal.
      result = await authenticationProbeResult(
        specification: specification,
        probe: probe,
        environment: environment,
        path: path,
        arguments: arguments,
        timeout: specification.versionRetryTimeout
      )
    }

    guard let result else { return .answered(nil) }
    guard !result.didTimeOut else { return .unanswered }
    guard let outcome = specification.authenticationOutcome else {
      return .answered(result.exitCode == 0)
    }
    return .answered(outcome(result))
  }

  private static func authenticationProbeResult(
    specification: CommandLineAgentSpecification,
    probe: any ProcessProbe,
    environment: [String: String],
    path: String,
    arguments: [String],
    timeout: Duration
  ) async -> ProbeResult? {
    try? await probe.run(
      executablePath: path,
      arguments: arguments,
      environment: AgentEnvironmentPolicy.environment(
        base: environment,
        additionalKeys: specification.additionalEnvironmentKeys
      ),
      workingDirectoryPath: nil,
      timeout: timeout
    )
  }
}

extension AgentSearchAttempt.Reason {
  /// Whether the binary did answer, by a failure: another copy may do better.
  fileprivate var isAnswer: Bool {
    switch self {
    case .refused, .exited: true
    case .missing, .storeAlias, .notExecutable, .timedOut: false
    }
  }
}

/// What a remediation needs in order to be actionable rather than a bare label.
///
/// A provider declares them once in its specification: "install Codex" without a link and
/// "sign in" without the command to type are not remediations, they are restatements.
struct AgentRemediationHints: Sendable {
  var documentationURL: URL?
  var authenticationCommandLine: String?

  init(documentationURL: URL? = nil, authenticationCommandLine: String? = nil) {
    self.documentationURL = documentationURL
    self.authenticationCommandLine = authenticationCommandLine
  }

  init(specification: CommandLineAgentSpecification) {
    self.init(
      documentationURL: specification.documentationURL,
      authenticationCommandLine: specification.authenticationCommandLine
    )
  }
}

enum AgentDiagnosticFactory {
  static func availability(
    descriptor: AgentDescriptor,
    state: AgentAvailabilityState,
    installation: AgentInstallation?,
    detail: String?,
    at date: Date,
    hints: AgentRemediationHints = AgentRemediationHints()
  ) -> AgentAvailability {
    let diagnostic = AgentDiagnostic(
      providerID: descriptor.id,
      providerName: descriptor.displayName,
      state: state,
      summary: summary(for: state, descriptor: descriptor),
      detail: detail,
      installation: installation,
      probedAt: date,
      remediations: remediations(for: state, hints: hints)
    )
    return AgentAvailability(state: state, installation: installation, diagnostic: diagnostic)
  }

  private static func summary(
    for state: AgentAvailabilityState,
    descriptor: AgentDescriptor
  ) -> String {
    let name = descriptor.displayName
    switch state {
    case .available:
      return String(
        localized: "\(name) is ready.", bundle: .module,
        comment: "An agent's name.")
    case .outdated(let found, let required):
      return String(
        localized:
          "\(name) \(found.description) is older than the required \(required.description).",
        bundle: .module,
        comment: "An agent's name, then two version numbers.")
    case .notFound:
      return HostPlatform.isMac
        ? String(
          localized: "\(name) was not found on this Mac.", bundle: .module,
          comment: "An agent's name.")
        : String(
          localized: "\(name) was not found on this computer.", bundle: .module,
          comment: "An agent's name. On Windows and Linux.")
    case .notExecutable:
      return String(
        localized: "The \(name) command exists but cannot be run.", bundle: .module,
        comment: "An agent's name.")
    case .unauthenticated:
      return String(
        localized: "\(name) is installed but not signed in.", bundle: .module,
        comment: "An agent's name.")
    case .probeFailed(let reason):
      // Saying "could not be inspected" about a command that simply stayed silent describes a
      // broken installation the user does not have.
      switch reason {
      case .timedOut:
        return String(
          localized: "\(name) did not answer in time.", bundle: .module,
          comment: "An agent's name.")
      case .cancelled:
        return String(
          localized: "The \(name) check was interrupted.", bundle: .module,
          comment: "An agent's name.")
      case .failed:
        return String(
          localized: "\(name) could not be inspected.", bundle: .module,
          comment: "An agent's name.")
      }
    }
  }

  private static func remediations(
    for state: AgentAvailabilityState,
    hints: AgentRemediationHints
  ) -> [AgentRemediation] {
    switch state {
    case .available:
      return [.retryDetection]
    case .outdated(_, let required):
      return [
        .update(minimumVersion: required, documentationURL: hints.documentationURL),
        .retryDetection,
      ]
    case .notFound, .notExecutable:
      // Installing again also repairs an executable that cannot be run.
      return [.install(documentationURL: hints.documentationURL), .retryDetection]
    case .unauthenticated:
      return [.authenticate(command: hints.authenticationCommandLine), .retryDetection]
    case .probeFailed:
      return [.retryDetection]
    }
  }
}
