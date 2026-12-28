import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

@Suite("Agent availability detection")
struct AgentAvailabilityProbeTests {
  private func probe(
    locator: any ExecutableLocator,
    processProbe: any ProcessProbe,
    descriptor: AgentDescriptor = TestFixtures.descriptor,
    timeToLive: Duration = .seconds(20),
    now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 0) }
  ) -> AgentAvailabilityProbe {
    AgentAvailabilityProbe(
      descriptor: descriptor,
      specification: TestFixtures.specification,
      locator: locator,
      probe: processProbe,
      environment: ["PATH": "/usr/bin", "HOME": "/Users/test"],
      timeToLive: timeToLive,
      now: now
    )
  }

  @Test("A recent enough CLI is available with its path, source and version")
  func reportsAvailableInstallation() async {
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .candidateDirectory)
      ),
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
      )
    ).availability(forceRefresh: false)

    #expect(availability.state == .available)
    #expect(availability.installation?.executablePath == "/opt/homebrew/bin/stub-agent")
    #expect(availability.installation?.source == .candidateDirectory)
    #expect(availability.installation?.version == AgentVersion(major: 2, minor: 4, patch: 1))
    #expect(availability.isUsable)
  }

  /// The first copy left that the search does not exclude, as the file system's locator answers.
  private final class CopiesLocator: ExecutableLocator, @unchecked Sendable {
    private let lock = NSLock()
    private var copies: [String]

    init(copies: [String]) { self.copies = copies }

    func remove(_ path: String) { lock.withLock { copies.removeAll { $0 == path } } }
    func isStillThere(_ path: String) -> Bool { lock.withLock { copies.contains(path) } }
    func locate(_ plan: ExecutableSearchPlan) async -> ExecutableLocation {
      lock.withLock { copies.first { !plan.excludedPaths.contains($0) } }
        .map { .found(path: $0, source: .candidateDirectory) } ?? .notFound
    }
  }

  @Test("An agent found ready is looked for again once its file is gone")
  func updatedAway() async {
    let locator = CopiesLocator(copies: [Self.first, Self.second])
    let subject = AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor, specification: TestFixtures.specification,
      locator: locator, probe: StubProcessProbe(defaultResponse: Self.answer),
      environment: ["PATH": "/usr/bin"], triesOtherCopies: true)
    #expect(
      await subject.availability(forceRefresh: false).installation?.executablePath == Self.first)
    locator.remove(Self.first)
    #expect(
      await subject.availability(forceRefresh: false).installation?.executablePath == Self.second)
  }

  @Test("A Store alias is not run, even chosen")
  func chosenStoreAlias() async {
    let alias = "/store/stub-agent"
    let probe = StubProcessProbe(defaultResponse: Self.answer)
    let availability = await AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor, specification: TestFixtures.specification,
      locator: FileSystemExecutableLocator(
        fileSystem: StubFileSystem(executables: [alias], storeAliases: [alias]),
        environment: ["PATH": "/usr/bin"], refreshed: { $0 }),
      probe: probe, environment: ["PATH": "/usr/bin"], chosenPath: { alias }
    ).availability(forceRefresh: false)
    #expect(availability.state == .notFound)
    #expect(availability.diagnostic.search?.attempts.map(\.reason) == [.storeAlias])
    #expect(probe.invocations.isEmpty)
  }

  private static let first = "/first/stub-agent"
  private static let second = "/second/stub-agent"

  /// Two copies of one agent: what each answers, and what detecting it says (#880).
  private func detectTwoCopies(
    first: Result<ProbeResult, ProbeError>, second: Result<ProbeResult, ProbeError>,
    triesOtherCopies: Bool = true, shell: (any ShellEnvironmentSource)? = nil,
    diagnostics: any DiagnosticLog = NullDiagnosticLog()
  ) async -> AgentAvailability {
    await AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor, specification: TestFixtures.specification,
      locator: CopiesLocator(copies: [Self.first, Self.second]),
      probe: StubProcessProbe(responses: [Self.first: first, Self.second: second]),
      environment: ["PATH": "/usr/bin", "HOME": "/Users/test"], diagnostics: diagnostics,
      shellEnvironment: shell, triesOtherCopies: triesOtherCopies
    ).availability(forceRefresh: false)
  }

  private static let answer = Result<ProbeResult, ProbeError>.success(
    ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
  private static let failure = Result<ProbeResult, ProbeError>.success(
    ProbeResult(exitCode: 1, standardError: "\n'node' is not recognized\nmore"))

  @Test("A copy that fails lets the next one answer, and is remembered")
  func nextCopy() async {
    let availability = await detectTwoCopies(first: Self.failure, second: Self.answer)
    #expect(availability.state == .available)
    #expect(availability.installation?.executablePath == Self.second)
    #expect(
      availability.diagnostic.search?.attempts == [
        AgentSearchAttempt(
          path: Self.first, reason: .exited(code: 1, message: "'node' is not recognized"))
      ])
    #expect(availability.diagnostic.explanations.isEmpty)
  }

  @Test("When every copy fails, the first is the one reported, and each says why")
  func everyCopyFails() async {
    let availability = await detectTwoCopies(
      first: Self.failure, second: .failure(.launchRefused(code: 5)))
    #expect(availability.state == .probeFailed(reason: .failed(exitCode: 1)))
    #expect(availability.installation?.executablePath == Self.first)
    #expect(
      availability.diagnostic.search?.attempts.map(\.reason) == [
        .exited(code: 1, message: "'node' is not recognized"), .refused(code: 5),
      ])
    #expect(availability.diagnostic.explanations.count == 2)
    // What a program wrote is for this screen only.
    #expect(!availability.diagnostic.exportText().contains("recognized"))
    #expect(availability.diagnostic.exportText().contains("(refused 5)"))
  }

  @Test("On the Mac the search keeps to the first copy; a silent one is waited for, not passed")
  func otherCopiesNotTried() async {
    let kept = await detectTwoCopies(
      first: Self.failure, second: Self.answer, triesOtherCopies: false)
    #expect(kept.installation?.executablePath == Self.first)
    #expect(!kept.isUsable)
    let silent = await detectTwoCopies(
      first: .success(ProbeResult(exitCode: -1, didTimeOut: true)), second: Self.answer)
    #expect(silent.state == .probeFailed(reason: .timedOut))
  }

  @Test("A node script that found no node is asked again with the shell's PATH")
  func shellPath() async {
    struct Shell: ShellEnvironmentSource {
      func environment() async -> [String: String]? { ["PATH": "/nvm/bin"] }
    }
    struct NodeScript: ProcessProbe {
      func run(
        executablePath: String, arguments: [String], environment: [String: String],
        workingDirectoryPath: String?, timeout: Duration
      ) async throws -> ProbeResult {
        environment["PATH"] == "/nvm/bin"
          ? ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1")
          : ProbeResult(exitCode: 127, standardError: "env: node: No such file")
      }
    }
    let availability = await AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor, specification: TestFixtures.specification,
      locator: StubLocator(location: .found(path: Self.first, source: .loginShell)),
      probe: NodeScript(), environment: ["PATH": "/usr/bin"], shellEnvironment: Shell()
    ).availability(forceRefresh: false)
    #expect(availability.state == .available)
  }

  @Test("The program the user chose is asked for alone, and never replaced")
  func chosenPath() async {
    let locator = FileSystemExecutableLocator(
      fileSystem: StubFileSystem(executables: ["/opt/homebrew/bin/stub-agent"]),
      environment: ["PATH": "/usr/bin"], refreshed: { $0 })
    let availability = await AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor, specification: TestFixtures.specification,
      locator: locator, probe: StubProcessProbe(defaultResponse: Self.answer),
      environment: ["PATH": "/usr/bin"], chosenPath: { "/gone/stub-agent" }
    ).availability(forceRefresh: false)
    #expect(availability.state == .notFound)
    #expect(
      availability.diagnostic.search?.attempts
        == [AgentSearchAttempt(path: "/gone/stub-agent", reason: .missing)])
  }

  @Test("A version below the minimum is outdated, not missing")
  func reportsOutdatedVersion() async {
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .candidateDirectory)
      ),
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 1.9.9"))
      )
    ).availability(forceRefresh: false)

    #expect(
      availability.state
        == .outdated(
          found: AgentVersion(major: 1, minor: 9, patch: 9),
          required: AgentVersion(major: 2, minor: 0, patch: 0)
        )
    )
    #expect(!availability.isUsable)
    #expect(
      availability.diagnostic.remediations.contains(
        .update(minimumVersion: AgentVersion(major: 2, minor: 0, patch: 0), documentationURL: nil)
      )
    )
  }

  @Test("An unreadable version does not disable the agent")
  func unparsableVersionStaysAvailable() async {
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "nightly build"))
      )
    ).availability(forceRefresh: false)

    #expect(availability.state == .available)
    #expect(availability.installation?.version == nil)
    #expect(availability.diagnostic.detail != nil)
  }

  @Test("Only a second silence in a row is a timeout")
  func reportsTimeoutAfterTwoAttempts() async {
    let processProbe = StubProcessProbe(
      defaultResponse: .success(ProbeResult(exitCode: -1, didTimeOut: true))
    )
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      processProbe: processProbe
    ).availability(forceRefresh: false)

    #expect(availability.state == .probeFailed(reason: .timedOut))
    #expect(!availability.isUsable)
    let versionProbes = processProbe.invocations.filter { $0.arguments == ["--version"] }
    #expect(versionProbes.count == 2)
    // The second attempt is the one that has to conclude, so it gets the wider budget.
    #expect(versionProbes.last?.timeout == TestFixtures.specification.versionRetryTimeout)
    #expect(versionProbes.first?.timeout == TestFixtures.specification.versionTimeout)
  }

  @Test("A CLI that answers on the retry is available, not broken")
  func retriesOnceAfterATimeout() async {
    let processProbe = ScriptedProcessProbe(responses: [
      .success(ProbeResult(exitCode: -1, didTimeOut: true)),
      .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1")),
    ])
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .candidateDirectory)
      ),
      processProbe: processProbe
    ).availability(forceRefresh: false)

    #expect(availability.state == .available)
    #expect(availability.installation?.version == AgentVersion(major: 2, minor: 4, patch: 1))
    #expect(processProbe.invocations.count == 2)
  }

  @Test("A timeout says the agent stayed silent, and offers to detect again first")
  func timeoutReadsAsTransient() async {
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: -1, didTimeOut: true))
      )
    ).availability(forceRefresh: false)

    #expect(availability.diagnostic.summary == "Stub Agent did not answer in time.")
    #expect(availability.diagnostic.remediations.first == .retryDetection)
  }

  @Test("A non zero exit code from the version probe is a probe failure, and is not retried")
  func reportsFailingVersionProbe() async {
    let processProbe = StubProcessProbe(
      defaultResponse: .success(ProbeResult(exitCode: 127, standardError: "not found"))
    )
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      processProbe: processProbe
    ).availability(forceRefresh: false)

    #expect(availability.state == .probeFailed(reason: .failed(exitCode: 127)))
    // An exit code is an answer: asking again would only double the wait for the same verdict.
    #expect(processProbe.invocations.count == 1)
    #expect(availability.diagnostic.summary == "Stub Agent could not be inspected.")
  }

  @Test("A binary that cannot be started is reported, not crashed on")
  func reportsLaunchFailure() async {
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      processProbe: StubProcessProbe(defaultResponse: .failure(.launchFailed))
    ).availability(forceRefresh: false)

    #expect(availability.state == .probeFailed(reason: .failed(exitCode: -1)))
  }

  @Test("A missing CLI offers install and retry, never a setting that does not exist")
  func missingCLIOffersRemediations() async {
    let availability = await probe(
      locator: StubLocator(location: .notFound),
      processProbe: StubProcessProbe()
    ).availability(forceRefresh: false)

    #expect(availability.state == .notFound)
    #expect(availability.installation == nil)
    #expect(
      availability.diagnostic.remediations == [
        .install(documentationURL: nil), .retryDetection,
      ])
  }

  @Test("A file that cannot run offers to install the agent again, then to detect again")
  func nonExecutableOffersInstall() async {
    let availability = await probe(
      locator: StubLocator(
        location: .notExecutable(path: "/opt/homebrew/bin/stub-agent", source: .candidateDirectory)
      ),
      processProbe: StubProcessProbe()
    ).availability(forceRefresh: false)

    #expect(availability.state == .notExecutable)
    #expect(
      availability.diagnostic.remediations == [
        .install(documentationURL: nil), .retryDetection,
      ])
  }

  @Test("An agent that could not be inspected offers only to detect again")
  func failedProbeOffersRetryOnly() async {
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      processProbe: StubProcessProbe(defaultResponse: .failure(.launchFailed))
    ).availability(forceRefresh: false)

    #expect(availability.state == .probeFailed(reason: .failed(exitCode: -1)))
    #expect(availability.diagnostic.remediations == [.retryDetection])
  }

  @Test("A non executable file is distinguished from a missing one")
  func reportsNonExecutable() async {
    let availability = await probe(
      locator: StubLocator(
        location: .notExecutable(path: "/opt/homebrew/bin/stub-agent", source: .candidateDirectory)
      ),
      processProbe: StubProcessProbe()
    ).availability(forceRefresh: false)

    #expect(availability.state == .notExecutable)
    #expect(availability.installation?.executablePath == "/opt/homebrew/bin/stub-agent")
  }

  @Test("A failing authentication command downgrades to unauthenticated without blocking")
  func detectsUnauthenticated() async {
    let specification = CommandLineAgentSpecification(
      binaryName: "stub-agent",
      authenticationArguments: ["auth", "status"]
    )
    let processProbe = StubProcessProbe(
      defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
    )
    let authenticationProbe = StubAuthenticationProbe(
      versionOutput: "stub-agent 2.4.1",
      authenticationExitCode: 1
    )

    let availability = await AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor,
      specification: specification,
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      probe: authenticationProbe,
      environment: [:],
      now: { Date(timeIntervalSince1970: 0) }
    ).availability(forceRefresh: false)

    #expect(availability.state == .unauthenticated)
    // Not being able to prove a sign in must never prevent launching the agent.
    #expect(availability.isUsable)
    #expect(processProbe.invocations.isEmpty)
  }

  @Test("A sign in check that answers on the retry is trusted, not ignored")
  func retriesTheAuthenticationProbeOnce() async {
    let specification = CommandLineAgentSpecification(
      binaryName: "stub-agent",
      authenticationArguments: ["auth", "status"]
    )
    let processProbe = ScriptedAuthenticationProbe(
      versionOutput: "stub-agent 2.4.1",
      authenticationResponses: [
        ProbeResult(exitCode: -1, didTimeOut: true),
        ProbeResult(exitCode: 1),
      ]
    )

    let availability = await AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor,
      specification: specification,
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      probe: processProbe,
      environment: [:],
      now: { Date(timeIntervalSince1970: 0) }
    ).availability(forceRefresh: false)

    // A first silence used to be read as "signed in", announcing a signed out agent as ready.
    #expect(availability.state == .unauthenticated)
    #expect(processProbe.authenticationInvocations.count == 2)
    #expect(processProbe.authenticationInvocations.first?.timeout == specification.versionTimeout)
    #expect(
      processProbe.authenticationInvocations.last?.timeout == specification.versionRetryTimeout
    )
  }

  @Test("A sign in check silent twice leaves the agent usable but says so")
  func reportsAnUnansweredAuthenticationProbe() async {
    let specification = CommandLineAgentSpecification(
      binaryName: "stub-agent",
      authenticationArguments: ["auth", "status"]
    )
    let processProbe = ScriptedAuthenticationProbe(
      versionOutput: "stub-agent 2.4.1",
      authenticationResponses: [ProbeResult(exitCode: -1, didTimeOut: true)]
    )

    let availability = await AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor,
      specification: specification,
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      probe: processProbe,
      environment: [:],
      now: { Date(timeIntervalSince1970: 0) }
    ).availability(forceRefresh: false)

    // Silence is not a verdict either way, so the agent stays launchable.
    #expect(availability.state == .available)
    #expect(processProbe.authenticationInvocations.count == 2)
    // But an export must not read as a clean bill of health.
    #expect(availability.diagnostic.detail?.contains("sign in check") == true)
  }

  @Test("A login shell that never answered is not a missing agent")
  func aSilentLoginShellIsNotAMissingAgent() async {
    let availability = await probe(
      locator: StubLocator(location: .timedOut),
      processProbe: StubProcessProbe()
    ).availability(forceRefresh: false)

    #expect(availability.state == .probeFailed(reason: .timedOut))
    #expect(availability.diagnostic.remediations.first == .retryDetection)
    // Being told to install a CLI that is already there is the verdict this avoids.
    #expect(!availability.diagnostic.remediations.contains(.install(documentationURL: nil)))
  }

  @Test("Concurrent callers share a single detection and the cache avoids further probes")
  func cachesAndCoalesces() async {
    let locator = CountingLocator(
      location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath),
      delay: .milliseconds(20)
    )
    let subject = probe(
      locator: locator,
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
      )
    )

    async let first = subject.availability(forceRefresh: false)
    async let second = subject.availability(forceRefresh: false)
    _ = await (first, second)
    _ = await subject.availability(forceRefresh: false)

    #expect(locator.invocationCount == 1)

    await subject.invalidate()
    _ = await subject.availability(forceRefresh: false)
    #expect(locator.invocationCount == 2)
  }

  @Test("Forcing a refresh always probes again")
  func forceRefreshBypassesCache() async {
    let locator = CountingLocator(
      location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
    )
    let subject = probe(
      locator: locator,
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
      )
    )

    _ = await subject.availability(forceRefresh: false)
    _ = await subject.availability(forceRefresh: true)

    #expect(locator.invocationCount == 2)
  }

  @Test("A detection started before an invalidation never repopulates the cache")
  func staleDetectionDoesNotRepopulateCache() async {
    let locator = ScriptedLocator(
      first: .found(path: "/old/stub-agent", source: .processPath),
      next: .found(path: "/custom/stub-agent", source: .userDefined))
    let subject = probe(
      locator: locator,
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
      )
    )

    async let inFlight = subject.availability(forceRefresh: false)
    await locator.firstCall.wait()
    await subject.setUserDefinedPath("/custom/stub-agent")
    locator.firstAnswer.open()
    _ = await inFlight

    // The stale result must not be served from the cache afterwards.
    _ = await subject.availability(forceRefresh: false)
    #expect(locator.invocationCount == 2)
  }

  @Test("A sub second time to live still caches")
  func subSecondTimeToLiveIsHonoured() async {
    let locator = CountingLocator(location: .notFound)
    let clock = MutableClock(start: Date(timeIntervalSince1970: 0))
    let subject = AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor,
      specification: TestFixtures.specification,
      locator: locator,
      probe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
      ),
      environment: [:],
      timeToLive: .milliseconds(500),
      now: { clock.now }
    )

    _ = await subject.availability(forceRefresh: false)
    clock.advance(by: 0.2)
    _ = await subject.availability(forceRefresh: false)
    #expect(locator.invocationCount == 1)

    clock.advance(by: 0.4)
    _ = await subject.availability(forceRefresh: false)
    #expect(locator.invocationCount == 2)
  }

  @Test("A cancelled probe is reported as cancelled, not as a launch failure, and is not retried")
  func reportsCancellation() async {
    let processProbe = StubProcessProbe(defaultResponse: .failure(.cancelled))
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      processProbe: processProbe
    ).availability(forceRefresh: false)

    #expect(availability.state == .probeFailed(reason: .cancelled))
    #expect(processProbe.invocations.count == 1)
  }

  @Test("A silent agent is detected again on the next screen")
  func aTransientFailureExpires() async {
    let locator = CountingLocator(
      location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
    )
    let clock = MutableClock(start: Date(timeIntervalSince1970: 0))
    let subject = probe(
      locator: locator,
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: -1, didTimeOut: true))
      ),
      now: { clock.now }
    )

    _ = await subject.availability(forceRefresh: false)
    clock.advance(by: 10)
    _ = await subject.availability(forceRefresh: false)
    #expect(locator.invocationCount == 1)

    // The next screen the user opens detects again by itself, instead of repeating a verdict
    // nobody trusts.
    clock.advance(by: 15)
    _ = await subject.availability(forceRefresh: false)
    #expect(locator.invocationCount == 2)
  }

  @Test("An agent whose remediation the user may be performing is detected again")
  func anUnauthenticatedAgentExpires() async {
    let specification = CommandLineAgentSpecification(
      binaryName: "stub-agent",
      authenticationArguments: ["auth", "status"]
    )
    let locator = CountingLocator(
      location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
    )
    let clock = MutableClock(start: Date(timeIntervalSince1970: 0))
    let subject = AgentAvailabilityProbe(
      descriptor: TestFixtures.descriptor,
      specification: specification,
      locator: locator,
      probe: StubAuthenticationProbe(versionOutput: "stub-agent 2.4.1", authenticationExitCode: 1),
      environment: [:],
      timeToLive: .seconds(20),
      now: { clock.now }
    )

    #expect(await subject.availability(forceRefresh: false).state == .unauthenticated)
    // Signing in happens in a terminal, next to the application: coming back to the sheet has to
    // be enough to see it, without the user having to find the detect button first.
    clock.advance(by: 25)
    _ = await subject.availability(forceRefresh: false)

    #expect(locator.invocationCount == 2)
  }

  @Test("A ready agent is detected once, and not again for the rest of the session")
  func aReadyAgentIsProbedOnce() async {
    let locator = CountingLocator(
      location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
    )
    let clock = MutableClock(start: Date(timeIntervalSince1970: 0))
    let subject = probe(
      locator: locator,
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
      ),
      now: { clock.now }
    )

    _ = await subject.availability(forceRefresh: false)
    // A CLI does not uninstall itself while the application runs; opening the sheet an hour
    // later must not cost a process.
    clock.advance(by: 3600)
    _ = await subject.availability(forceRefresh: false)
    #expect(locator.invocationCount == 1)

    // Only an explicit detection, or a new user defined path, looks again.
    _ = await subject.availability(forceRefresh: true)
    #expect(locator.invocationCount == 2)
  }

  @Test("A failing probe still reports where the executable was found")
  func failingProbeKeepsThePath() async {
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .candidateDirectory)
      ),
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: -1, didTimeOut: true))
      )
    ).availability(forceRefresh: false)

    #expect(availability.installation?.executablePath == "/opt/homebrew/bin/stub-agent")
    #expect(availability.installation?.source == .candidateDirectory)
  }

  @Test("A warning printed before the version does not change the detected version")
  func ignoresUnrelatedNumbersInOutput() async {
    let availability = await probe(
      locator: StubLocator(
        location: .found(path: "/opt/homebrew/bin/stub-agent", source: .processPath)
      ),
      processProbe: StubProcessProbe(
        defaultResponse: .success(
          ProbeResult(
            exitCode: 0,
            standardOutput: "warning: requires Node 18.0.0\nstub-agent 2.4.1"
          )
        )
      )
    ).availability(forceRefresh: false)

    #expect(availability.state == .available)
    #expect(availability.installation?.version == AgentVersion(major: 2, minor: 4, patch: 1))
  }

  @Test("Setting a user defined path invalidates the cached detection")
  func userPathInvalidatesCache() async {
    let locator = CountingLocator(
      location: .found(path: "/opt/homebrew/bin/stub-agent", source: .userDefined)
    )
    let subject = probe(
      locator: locator,
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
      )
    )

    _ = await subject.availability(forceRefresh: false)
    await subject.setUserDefinedPath("/custom/stub-agent")
    _ = await subject.availability(forceRefresh: false)

    #expect(locator.invocationCount == 2)
  }

  @Test("A forced refresh is not overwritten by the slower detection it supersedes")
  func forcedRefreshSupersedesTheDetectionInFlight() async {
    let locator = ScriptedLocator(
      first: .notFound,
      next: .found(path: "/opt/homebrew/bin/stub-agent", source: .candidateDirectory))
    let subject = probe(
      locator: locator,
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
      )
    )

    async let pending = subject.availability(forceRefresh: false)
    await locator.firstCall.wait()
    // Should the refresh ever wait for the detection in flight, the test fails instead of hanging.
    let release = Task {
      try await Task.sleep(for: .seconds(30))
      locator.firstAnswer.open()
    }
    let refreshed = await subject.availability(forceRefresh: true)
    release.cancel()
    locator.firstAnswer.open()
    _ = await pending

    #expect(refreshed.state == .available)
    // The slow detection landed last; it must not have repopulated the cache with its result.
    #expect(await subject.availability(forceRefresh: false).state == .available)
  }

  @Test("A caller waiting on an invalidated detection is re-probed, not handed its cancellation")
  func waiterIsReprobedAfterAnInvalidation() async throws {
    let locator = ScriptedLocator(
      first: .notFound, next: .found(path: "/custom/bin/stub-agent", source: .userDefined))
    let subject = probe(
      locator: locator,
      processProbe: StubProcessProbe(
        defaultResponse: .success(ProbeResult(exitCode: 0, standardOutput: "stub-agent 2.4.1"))
      )
    )

    async let owner = subject.availability(forceRefresh: false)
    await locator.firstCall.wait()
    async let waiter = subject.availability(forceRefresh: false)
    // Time for it to wait too; come later, it makes a detection of its own, which is as good.
    try await Task.sleep(for: .milliseconds(50))
    await subject.setUserDefinedPath("/custom/bin/stub-agent")
    locator.firstAnswer.open()

    let results = await [owner, waiter]
    #expect(results.allSatisfy { $0.state == .available })
  }
}

/// Answers the version probe and the authentication probe differently.
private struct StubAuthenticationProbe: ProcessProbe {
  let versionOutput: String
  let authenticationExitCode: Int32

  func run(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    workingDirectoryPath: String?,
    timeout: Duration
  ) async throws -> ProbeResult {
    guard arguments == ["--version"] else {
      return ProbeResult(exitCode: authenticationExitCode)
    }
    return ProbeResult(exitCode: 0, standardOutput: versionOutput)
  }

}

/// Answers the version straight away and the sign in check from a script, so a retry on the
/// authentication command can be observed.
private final class ScriptedAuthenticationProbe: ProcessProbe, @unchecked Sendable {
  private let lock = NSLock()
  private let versionOutput: String
  private var authenticationResponses: [ProbeResult]
  private let last: ProbeResult
  private var recorded: [StubProcessProbe.Invocation] = []

  init(versionOutput: String, authenticationResponses: [ProbeResult]) {
    precondition(!authenticationResponses.isEmpty)
    self.versionOutput = versionOutput
    self.authenticationResponses = authenticationResponses
    last = authenticationResponses[authenticationResponses.count - 1]
  }

  var authenticationInvocations: [StubProcessProbe.Invocation] {
    lock.withLock { recorded.filter { $0.arguments != ["--version"] } }
  }

  func run(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    workingDirectoryPath: String?,
    timeout: Duration
  ) async throws -> ProbeResult {
    lock.withLock {
      recorded.append(
        StubProcessProbe.Invocation(
          executablePath: executablePath,
          arguments: arguments,
          timeout: timeout
        )
      )
      guard arguments != ["--version"] else {
        return ProbeResult(exitCode: 0, standardOutput: versionOutput)
      }
      return authenticationResponses.isEmpty ? last : authenticationResponses.removeFirst()
    }
  }
}
