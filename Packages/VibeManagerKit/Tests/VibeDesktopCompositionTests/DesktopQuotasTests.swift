import Foundation
import Testing
import VibeDomain

@testable import VibeApplication
@testable import VibeDesktopComposition
@testable import VibePresentation

/// The Quotas button of Windows and Linux and its popover (#920), on the application composed for
/// real: what the Mac's say, in the same order.
@MainActor
@Suite("Every account's quotas outside the Mac")
struct DesktopQuotasTests {
  private struct Reporter: AgentQuotaReporting {
    let reading: AccountQuotaReading
    var quotaPageURL: URL? { nil }
    func readQuota() async -> AccountQuotaReading { reading }
  }

  private static let page = URL(string: "https://example.com/usage")!

  private static func withModel(_ body: @MainActor (AppModel) async throws -> Void) async throws {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeQuotas-\(UUID().uuidString)", isDirectory: true)
    let suite = "polyvibe-quotas-tests-\(UUID().uuidString)"
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: data)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
    let environment = DesktopEnvironment(
      configuration: DesktopEnvironment.Configuration(
        environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
        hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite))
    await environment.appModel.load()
    try await body(environment.appModel)
  }

  private static func measured(_ share: Double, plan: String? = nil) -> AccountQuotaReading {
    .measured(
      AccountQuota(
        windows: [
          QuotaWindow(
            id: "w", kind: .weekly, usedFraction: share,
            resetsAt: Date().addingTimeInterval(3_600))
        ], plan: plan, measuredAt: Date()))
  }

  private static func connect(
    _ accounts: [(id: String, name: String, reading: AccountQuotaReading)], to model: AppModel
  ) async throws {
    let quotas = try #require(model.usage?.quotas)
    quotas.connect(
      accounts: accounts.map {
        (
          QuotaModel.Account(
            id: $0.id, name: $0.name, symbolName: "asterisk",
            usageURL: $0.id == "claude-code" ? page : nil),
          Reporter(reading: $0.reading)
        )
      })
    await quotas.refresh()
  }

  private static func buttons(_ lines: [InspectorLine]) -> [InspectorCommand] {
    lines.compactMap {
      switch $0.kind {
      case .button(_, let command), .link(_, let command): command
      default: nil
      }
    }
  }

  private static func captions(_ lines: [InspectorLine]) -> [String] {
    lines.compactMap { if case .caption(let text) = $0.kind { text } else { nil } }
  }

  private static func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<300 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  @Test("The dial points at the window nearest its limit, and its words name what is blocked")
  func dial() async throws {
    try await Self.withModel { model in
      let pane = AccountQuotasPane(model: model)
      var button = try #require(pane.button)
      #expect(button.level == .unknown && button.needle == 0)
      #expect(button.help == "Quotas, no figure yet")

      try await Self.connect(
        [("a", "One", Self.measured(0.3)), ("b", "Two", Self.measured(0.85))], to: model)
      button = try #require(pane.button)
      #expect(button.level == .near && button.needle == 0.85)
      #expect(button.help.hasPrefix("Quotas, nearest limit: ") && button.help.contains("85"))

      try await Self.connect([("c", "Three", Self.measured(1))], to: model)
      button = try #require(pane.button)
      #expect(button.level == .reached)
      #expect(button.help.hasPrefix("Quotas, limit reached: Three, "))
    }
  }

  @Test("No account, then each with its plan, its cost and its windows, and the total last")
  func accounts() async throws {
    try await Self.withModel { model in
      let pane = AccountQuotasPane(model: model)
      #expect(Self.captions(pane.lines) == ["No account can tell its quota."])

      try await Self.connect(
        [
          ("claude-code", "Claude Code", Self.measured(0.4, plan: "max")),
          ("other", "Other", .unavailable(.signedOut)),
        ], to: model)
      let lines = pane.lines
      #expect(lines.first?.kind == .heading("Quotas"))
      let accounts = lines.compactMap { line -> String? in
        guard case .account(let name, _, let plan, let value) = line.kind else { return nil }
        #expect(value == "No session in 30 days" && line.tone == .secondary)
        return "\(name) \(plan ?? "-")"
      }
      #expect(accounts == ["Claude Code Max", "Other -"])
      #expect(lines.filter { $0.kind == .separator }.count == 2)
      // Far from its limit: green, as on the Mac.
      #expect(lines.contains { if case .gauge = $0.kind { $0.tone == .good } else { false } })
      #expect(
        Self.captions(lines).contains(QuotaPresentation.unavailable(.signedOut, locale: .current)))
      #expect(Self.buttons(lines) == [.openUsagePage("claude-code")])
      #expect(pane.perform(.openUsagePage("claude-code")) == Self.page)
      #expect(pane.perform(.openUsagePage("other")) == nil)
      #expect(
        lines.contains { $0.kind == .value(label: "API equivalent · last 30 days", value: "—") })
    }
  }

  @Test("A signed-out account offers its sign-in, and says where it stands")
  func signIn() async throws {
    try await Self.withModel { model in
      let agent = AgentProviderID("codex")
      let pane = AccountQuotasPane(model: model)
      try await Self.connect([("codex", "Codex", .unavailable(.signedOut))], to: model)
      #expect(Self.buttons(pane.lines).isEmpty)
      model.agentsSigningIn = [agent]
      model.signInRoutes[agent] = (.browser, Date())
      #expect(Self.buttons(pane.lines) == [.signIn("codex")])

      let reason = QuotaPresentation.unavailable(.signedOut, locale: .current)
      model.signIns[agent] = .running
      #expect(Self.buttons(pane.lines) == [.cancelSignIn("codex")])
      #expect(Self.captions(pane.lines).contains("Signing in to Codex in the browser…"))
      #expect(!Self.captions(pane.lines).contains(reason))

      model.signIns[agent] = .otherAccount(
        expected: "pro@x.io", actual: "perso@x.io", at: Date(), awaited: false)
      #expect(Self.buttons(pane.lines) == [.signIn("codex"), .keepAccount("codex")])
      #expect(
        Self.captions(pane.lines).contains(
          "Codex is now signed in to perso@x.io, not pro@x.io."))

      model.signIns[agent] = .sameAccount(as: "Codex 2")
      #expect(Self.buttons(pane.lines) == [.signIn("codex")])
      #expect(
        Self.captions(pane.lines).contains("Codex is signed in to the same account as Codex 2."))
      // Said once: it goes with the popover.
      pane.opened()
      pane.closed()
      #expect(model.signIns[agent] == nil)
    }
  }

  @Test("As tall as the screen allows, and two short words of a total on one line")
  func room() {
    #expect(InspectorLine.quotasHeight(onScreen: 1_080) == 920)
    #expect(InspectorLine.quotasHeight(onScreen: 480) == 460)
    let total = InspectorLine(
      .value(label: String(repeating: "a", count: 40), value: "≈ 127 €"))
    #expect(!total.isStacked(in: InspectorLine.quotasWidth))
    #expect(total.isStacked(in: InspectorLine.width))
  }

  @Test("Open, every account is asked; closed, what followed it ends")
  func watching() async throws {
    try await Self.withModel { model in
      let pane = AccountQuotasPane(model: model)
      let quotas = try #require(model.usage?.quotas)
      quotas.connect(accounts: [
        (
          QuotaModel.Account(id: "a", name: "One", symbolName: "asterisk"),
          Reporter(reading: Self.measured(0.5))
        )
      ])
      #expect(quotas.entry(for: "a") == nil)
      #expect(quotas.watched == [])
      pane.opened()
      pane.opened()
      #expect(await Self.eventually { quotas.entry(for: "a") != nil })
      // Every account, not some.
      #expect(quotas.watched == nil)
      pane.closed()
      #expect(quotas.watched == [])
      pane.closed()
      #expect(pane.button?.needle == 0.5)
    }
  }
}
