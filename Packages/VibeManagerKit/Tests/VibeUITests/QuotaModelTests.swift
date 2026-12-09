import Foundation
import Testing
import VibeApplication
import os

@testable import VibePresentation
@testable import VibeUI

@Suite("Quotas: the gauge, the words and the accounts")
@MainActor
struct QuotaModelTests {
  private let now = Date(timeIntervalSince1970: 1_795_360_000)
  private let english = Locale(identifier: "en_US")

  final class Fixed: AgentQuotaReporting, @unchecked Sendable {
    var reading: AccountQuotaReading
    var calls = 0
    init(_ reading: AccountQuotaReading) { self.reading = reading }
    func readQuota() async -> AccountQuotaReading {
      calls += 1
      return reading
    }
    var quotaPageURL: URL? { nil }
  }

  private func quota(_ shares: Double..., resetsAt: Date? = nil) -> AccountQuotaReading {
    .measured(
      AccountQuota(
        windows: shares.enumerated().map {
          QuotaWindow(
            id: "w\($0.offset)", kind: .weekly, usedFraction: $0.element, resetsAt: resetsAt)
        }, measuredAt: now))
  }

  @Test("Green under four fifths, orange from 80 % to 99 %, red at the limit")
  func levels() {
    #expect(QuotaGauge.level(for: 0.79) == .normal)
    #expect(QuotaGauge.level(for: 0.80) == .near)
    #expect(QuotaGauge.level(for: 0.99) == .near)
    #expect(QuotaGauge.level(for: 1) == .reached)
    let gauge = QuotaGauge(level: .near, usedFraction: 0.82)
    #expect(gauge.needle(.used) == 0.82)
    #expect(abs(gauge.needle(.remaining) - 0.18) < 0.0001)
    #expect(QuotaGauge(level: .unknown, usedFraction: nil).needle(.used) == 0)
  }

  @Test("The gauge follows the window nearest its limit, every account together")
  func gauge() async {
    let model = QuotaModel()
    let codex = Fixed(quota(0.3, 0.85))
    let claude = Fixed(quota(0.1))
    model.connect(accounts: [
      (QuotaModel.Account(id: "codex", name: "Codex", symbolName: "c"), codex),
      (QuotaModel.Account(id: "claude-code", name: "Claude Code", symbolName: "c"), claude),
    ])
    #expect(model.gauge(at: now).level == .unknown)
    await model.refresh()
    #expect(model.gauge(at: now) == QuotaGauge(level: .near, usedFraction: 0.85))
    #expect(model.blocked(at: now).isEmpty)
    // Asked again within thirty seconds: the CLI is not.
    await model.refresh()
    #expect(codex.calls == 1)
  }

  @Test("A reading wanted since a moment asks the CLI again, even within thirty seconds (#600)")
  func readingSince() async {
    let model = QuotaModel()
    let codex = Fixed(quota(0.5))
    model.connect(accounts: [
      (QuotaModel.Account(id: "codex", name: "Codex", symbolName: "c"), codex)
    ])
    await model.refresh()
    _ = await model.reading(of: "codex", since: .distantPast)
    #expect(codex.calls == 1)
    let entry = await model.reading(of: "codex", since: Date())
    #expect(codex.calls == 2)
    #expect(entry?.reading == quota(0.5))
    #expect(await model.reading(of: "claude-code", since: .distantPast) == nil)
  }

  @Test("Signed in again, the account is asked at once, its signed-out reading gone (#678)")
  func signedIn() async {
    let model = QuotaModel()
    let claude = Fixed(.unavailable(.signedOut))
    model.connect(accounts: [
      (QuotaModel.Account(id: "claude-code", name: "Claude Code", symbolName: "c"), claude)
    ])
    await model.refresh()
    claude.reading = quota(0.4)
    await model.signedIn("claude-code")
    #expect(claude.calls == 2)
    #expect(model.entry(for: "claude-code")?.reading == quota(0.4))
    #expect(model.asking.isEmpty)
    await model.signedIn("codex")
    #expect(model.asking.isEmpty)
  }

  /// Answers one after the other, each when the test says.
  final class HeldFirst: AgentQuotaReporting, @unchecked Sendable {
    let before: AccountQuotaReading
    let after: AccountQuotaReading
    let started = ProbeGate()
    let released = ProbeGate()
    private let calls = OSAllocatedUnfairLock(initialState: 0)
    init(before: AccountQuotaReading, after: AccountQuotaReading) {
      self.before = before
      self.after = after
    }
    func readQuota() async -> AccountQuotaReading {
      let call = calls.withLock { value in
        value += 1
        return value
      }
      guard call == 1 else { return after }
      await started.open()
      await released.wait()
      return before
    }
    var quotaPageURL: URL? { nil }
  }

  @Test("A reading asked before the sign-in never replaces the one asked after it (#678)")
  func signedInWhileAsking() async {
    let model = QuotaModel()
    let claude = HeldFirst(before: .unavailable(.signedOut), after: quota(0.4))
    model.connect(accounts: [
      (QuotaModel.Account(id: "claude-code", name: "Claude Code", symbolName: "c"), claude)
    ])
    let polling = Task { await model.refresh() }
    await claude.started.wait()
    await model.signedIn("claude-code")
    #expect(model.entry(for: "claude-code")?.reading == quota(0.4))
    await claude.released.open()
    await polling.value
    #expect(model.entry(for: "claude-code")?.reading == quota(0.4))
    #expect(model.asking.isEmpty)
  }

  @Test("The last account's figures do not come back as the new one's when its CLI fails (#678)")
  func signedInThenFailed() async {
    let model = QuotaModel()
    let claude = Fixed(quota(0.95))
    model.connect(accounts: [
      (QuotaModel.Account(id: "claude-code", name: "Claude Code", symbolName: "c"), claude)
    ])
    await model.refresh()
    claude.reading = .unavailable(.failed)
    await model.signedIn("claude-code")
    #expect(model.entry(for: "claude-code")?.reading == .unavailable(.failed))
  }

  @Test("A sign-in that failed is past once the quota was measured (#678)")
  func signInFailurePast() async throws {
    let model = QuotaModel()
    model.connect(accounts: [
      (QuotaModel.Account(id: "codex", name: "Codex", symbolName: "c"), Fixed(quota(0.5)))
    ])
    #expect(model.isSignInFailureCurrent(of: "codex", at: .distantPast.addingTimeInterval(1)))
    await model.refresh()
    let readAt = try #require(model.entry(for: "codex")?.readAt)
    #expect(!model.isSignInFailureCurrent(of: "codex", at: readAt.addingTimeInterval(-1)))
    #expect(model.isSignInFailureCurrent(of: "codex", at: readAt.addingTimeInterval(1)))
  }

  @Test("A signed-out account offers to sign in, then says where that stands (#678)")
  func signInSteps() {
    let app = AppModel(repository: WorkspaceRepository(sessions: []))
    let agent = AgentProviderID("claude-code")
    let signIn = QuotaSignIn(model: app, account: "claude-code")
    // Not an agent that signs in by itself: Antigravity.
    #expect(signIn.step(isSignedOut: true) == nil)
    app.agentsSigningIn = [agent]
    // Until its CLI said how, and for a key a sign-in would replace.
    #expect(signIn.step(isSignedOut: true) == nil)
    app.signInRoutes[agent] = (.elsewhere, now)
    #expect(signIn.step(isSignedOut: true) == nil)
    app.signInRoutes[agent] = (.browser, now)
    #expect(signIn.step(isSignedOut: true) == .offer)
    #expect(signIn.step(isSignedOut: false) == nil)

    let failed = AgentSignInProgress.failed(detail: "No browser", at: now)
    for progress in [AgentSignInProgress.running, failed] {
      app.signIns[agent] = progress
      #expect(signIn.step(isSignedOut: true) == .progress(progress))
      // Another account's sign-in, tried again: its quota shows meanwhile.
      #expect(signIn.step(isSignedOut: false) == .progress(progress))
      #expect(!QuotaSignIn.showsReason(.signedOut, step: .progress(progress)))
    }
    #expect(
      QuotaSignIn.showsReason(.signedOut, step: .progress(.failed(detail: nil, at: now))))
    #expect(QuotaSignIn.showsReason(.signedOut, step: .offer))

    // The wrong account: asked beside its quota.
    let other = AgentSignInProgress.otherAccount(
      expected: "pro@x.io", actual: "perso@x.io", at: now, awaited: false)
    app.signIns[agent] = other
    #expect(signIn.step(isSignedOut: false) == .progress(other))
  }

  @Test("A spent window is blocked until it comes back; tracking off shows and asks nothing")
  func blockedAndTrackingOff() async {
    let model = QuotaModel()
    let reset = now.addingTimeInterval(3_600)
    let agy = Fixed(quota(1, resetsAt: reset))
    model.connect(accounts: [
      (QuotaModel.Account(id: "antigravity", name: "Antigravity", symbolName: "s"), agy)
    ])
    await model.refresh()
    #expect(model.blocked(at: now).map(\.0.id) == ["antigravity"])
    #expect(model.gauge(at: now).level == .reached)
    #expect(model.blocked(at: reset.addingTimeInterval(1)).isEmpty)
    #expect(model.gauge(at: reset.addingTimeInterval(1)).level == .unknown)

    let off = QuotaModel()
    off.isTrackingEnabled = { false }
    let probe = Fixed(quota(0.5))
    off.connect(accounts: [(QuotaModel.Account(id: "codex", name: "Codex", symbolName: "c"), probe)]
    )
    await off.refresh()
    #expect(probe.calls == 0)
    #expect(off.gauge(at: now).level == .unknown)
  }

  @Test("Each popover watches its own accounts, and stops its own watch")
  func watches() {
    let model = QuotaModel(watchInterval: .seconds(3_600))
    model.connect(accounts: [
      (QuotaModel.Account(id: "claude-code", name: "Claude Code", symbolName: "c"), Fixed(quota())),
      (QuotaModel.Account(id: "codex", name: "Codex", symbolName: "c"), Fixed(quota())),
      (QuotaModel.Account(id: "antigravity", name: "Antigravity", symbolName: "s"), Fixed(quota())),
    ])
    // A session's popover: its account alone, every minute.
    let session = model.startWatching(["codex"])
    #expect(model.watched == ["codex"])
    // The Quotas popover opened beside it: every account.
    let all = model.startWatching()
    #expect(model.watched == nil)
    model.stopWatching(all)
    #expect(model.watched == ["codex"])
    // The same watch stopped twice changes nothing more.
    model.stopWatching(all)
    #expect(model.watched == ["codex"])
    model.stopWatching(session)
    #expect(model.watched == [])
  }

  /// A reading that answers once released.
  final class Held: AgentQuotaReporting, @unchecked Sendable {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private let lock = NSLock()
    let reading: AccountQuotaReading
    init(_ reading: AccountQuotaReading) { self.reading = reading }
    func readQuota() async -> AccountQuotaReading {
      await withCheckedContinuation { continuation in
        let now = lock.withLock {
          if released { return true }
          self.continuation = continuation
          return false
        }
        if now { continuation.resume() }
      }
      return reading
    }
    func release() {
      let waiting = lock.withLock {
        released = true
        defer { continuation = nil }
        return continuation
      }
      waiting?.resume()
    }
    var quotaPageURL: URL? { nil }
  }

  @Test("Tracking turned off while an account is asked: its answer is not kept")
  func trackingOffMeanwhile() async {
    let model = QuotaModel()
    let held = Held(quota(0.5))
    model.connect(accounts: [
      (QuotaModel.Account(id: "codex", name: "Codex", symbolName: "c"), held)
    ])
    let asking = Task { await model.refresh() }
    while model.asking.isEmpty { await Task.yield() }
    var tracking = true
    model.isTrackingEnabled = { tracking }
    tracking = false
    await model.trackingChanged(false)
    held.release()
    await asking.value
    #expect(model.entry(for: "codex") == nil)
    #expect(model.asking.isEmpty)
  }

  @Test("Used or left is kept, the same for every agent")
  func display() throws {
    let defaults = try #require(UserDefaults(suiteName: "QuotaModelTests-\(UUID().uuidString)"))
    let model = QuotaModel(defaults: defaults)
    #expect(model.display == .used)
    model.display = .remaining
    #expect(QuotaModel(defaults: defaults).display == .remaining)
  }

  @Test("The words of a window, in both displays, before and after it resets")
  func words() {
    let window = QuotaWindow(
      id: "primary", kind: .minutes(300), usedFraction: 0.82,
      resetsAt: now.addingTimeInterval(2 * 3_600))
    #expect(QuotaPresentation.name(of: window, locale: english) == "5 hours")
    // A window whose CLI gave no length is not “0 minutes”.
    let unknown = QuotaWindow(id: "primary", kind: .minutes(0), usedFraction: 0.1, resetsAt: nil)
    #expect(QuotaPresentation.name(of: unknown, locale: english) == "Usage limit")
    #expect(QuotaPresentation.share(of: window, display: .used, locale: english) == "82% used")
    #expect(QuotaPresentation.share(of: window, display: .remaining, locale: english) == "18% left")
    #expect(
      QuotaPresentation.reset(of: window, now: now, locale: english)?.hasPrefix("resets ") == true)
    #expect(
      QuotaPresentation.reset(of: window, now: now.addingTimeInterval(3 * 3_600), locale: english)
        == "reset since")
    #expect(
      QuotaPresentation.name(
        of: QuotaWindow(id: "s", kind: .weeklyModel("Fable"), usedFraction: 0, resetsAt: nil),
        locale: english) == "Week · Fable")
    #expect(
      QuotaPresentation.age(of: now, now: now.addingTimeInterval(10), locale: english) == "just now"
    )
    let spoken = QuotaPresentation.spoken(
      window, account: "Codex", display: .used, now: now, locale: english)
    #expect(spoken.hasPrefix("Codex, 5 hours, 82% used, resets "))
  }
}

@Suite("Costs in the currency chosen")
struct CostConversionTests {
  private let french = Locale(identifier: "fr_FR")

  @Test("A cost is converted at the rate known, and stays in dollars without one")
  func converted() throws {
    let rates = ExchangeRates(
      day: "2026-11-20", fetchedAt: Date(), perEuro: ["USD": Decimal(string: "1.25")!])
    let euro = CostConversion.make(code: "EUR", rates: rates)
    #expect(euro.code == "EUR")
    #expect(euro.perDollar == Decimal(string: "0.8"))
    #expect(UsagePresentation.cost(10, locale: french, conversion: euro) == "≈ 8,00\u{a0}€")
    #expect(CostConversion.make(code: "JPY", rates: rates) == .dollar)
    #expect(CostConversion.make(code: "EUR", rates: nil) == .dollar)
    #expect(UsagePresentation.cost(10, locale: french, conversion: .dollar).hasPrefix("≈ 10,00"))
    // Below a cent once converted: never a zero.
    #expect(
      UsagePresentation.cost(Decimal(string: "0.005")!, locale: french, conversion: euro)
        .hasPrefix("< 0,01"))
    let note = try #require(
      UsagePresentation.conversionNote(euro, locale: Locale(identifier: "en_US")))
    #expect(note.contains("2026-11-20"))
    #expect(UsagePresentation.conversionNote(.dollar) == nil)
  }
}
