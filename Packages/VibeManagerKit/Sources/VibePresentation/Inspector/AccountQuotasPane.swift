import Foundation
import Observation
import VibeApplication
import VibeDomain

/// The Quotas button of the window's bar and its popover on Windows and Linux (#920): what the
/// Mac's `QuotasToolbarButton` and `QuotasPopover` show (#599), in the same order and by the same
/// rules.
///
/// It reads `QuotaModel` and `UsageModel` and keeps no copy of them. What changes with the time
/// alone, the age of a figure or a window that came back, is read again by whoever draws it.
@MainActor
public final class AccountQuotasPane {
  /// The button: a dial whose needle points at the window nearest its limit, every account
  /// together, and whose colour says how near.
  public struct Button: Equatable, Sendable {
    /// From 0 on the left to 1 on the right.
    public let needle: Double
    public let level: QuotaGauge.Level
    /// “Quotas, nearest limit: 82 % used”: its tooltip, and its name to a screen reader.
    public let help: String
  }

  public let model: AppModel
  private let now: @MainActor () -> Date
  private var watch: UUID?
  /// Which opening is on screen: what followed an earlier one ends.
  private var opening = 0

  public init(model: AppModel, now: @escaping @MainActor () -> Date = { Date() }) {
    self.model = model
    self.now = now
  }

  /// `nil` when usage is not composed.
  public var button: Button? {
    guard let quotas = model.usage?.quotas else { return nil }
    let now = now()
    let gauge = quotas.gauge(at: now)
    return Button(
      needle: gauge.needle(quotas.display), level: gauge.level,
      help: QuotasWording.help(quotas: quotas, gauge: gauge, now: now, locale: .interface))
  }

  // MARK: - The popover

  /// Every account is asked now, then every minute until it closes.
  public func opened() {
    guard watch == nil, let usage = model.usage else { return }
    opening += 1
    watch = usage.quotas.startWatching()
    // The costs of thirty days need every session's transcripts.
    usage.startWatching()
    // What the popover needs to offer the sign-in.
    Task { [model] in await model.loadSigningAgents() }
    lookUpSignIns(of: opening)
  }

  public func closed() {
    guard let watch, let usage = model.usage else { return }
    self.watch = nil
    opening += 1
    usage.quotas.stopWatching(watch)
    usage.stopWatching()
    // What it said of the accounts shown goes with it; a question stays until it is answered.
    guard usage.isTrackingEnabled else { return }
    for agent in usage.quotas.accounts.map({ AgentProviderID($0.id) }) {
      if case .sameAccount? = model.signIns[agent] { model.leaveSignIn(of: agent) }
    }
  }

  /// How a signed-out account is signed in again is asked before it is offered.
  private func lookUpSignIns(of opening: Int) {
    guard opening == self.opening, let quotas = model.usage?.quotas else { return }
    let signedOut = withObservationTracking {
      quotas.accounts.compactMap { account -> (agent: AgentProviderID, readAt: Date)? in
        guard let entry = quotas.entry(for: account.id),
          entry.reading == .unavailable(.signedOut)
        else { return nil }
        return (AgentProviderID(account.id), entry.readAt)
      }
    } onChange: { [weak self] in
      // Called as the change begins: read again once it is made.
      Task { @MainActor in self?.lookUpSignIns(of: opening) }
    }
    for (agent, readAt) in signedOut { model.lookUpSignInRoute(of: agent, after: readAt) }
  }

  /// Every account plugged in, then the total.
  public var lines: [InspectorLine] {
    guard let usage = model.usage else { return [] }
    let quotas = usage.quotas
    let locale = Locale.interface
    var lines = [InspectorLine(.heading(QuotasWording.title))]
    guard usage.isTrackingEnabled else {
      return lines + [.caption(QuotaPresentation.unavailable(.trackingOff, locale: locale))]
    }
    guard !quotas.accounts.isEmpty else { return lines + [.caption(QuotasWording.noAccount)] }
    let builder = UsageLines(agentNames: model.agentNames, now: now())
    for account in quotas.accounts {
      lines += self.lines(of: account, in: usage, builder: builder)
      lines.append(InspectorLine(.separator))
    }
    return lines + total(of: usage, locale: locale)
  }

  private func lines(
    of account: QuotaModel.Account, in usage: UsageModel, builder: UsageLines
  ) -> [InspectorLine] {
    let quotas = usage.quotas
    let entry = quotas.entry(for: account.id)
    let estimate = usage.accountCosts[account.id]
    let cost = QuotasWording.cost(estimate, locale: builder.locale)
    let plan = entry?.reading.quota?.plan?.capitalized
    var lines = [
      InspectorLine(
        .account(account.name, symbolName: account.symbolName, plan: plan, value: cost),
        tone: estimate?.hasPrice == true ? .primary : .secondary, help: QuotasWording.costHelp)
    ]
    let isSignedOut = entry?.reading == .unavailable(.signedOut)
    let step = QuotaSignIn(model: model, account: account.id).step(isSignedOut: isSignedOut)
    var showsWindows = true
    if case .unavailable(let reason)? = entry?.reading {
      showsWindows = QuotaSignIn.showsReason(reason, step: step)
    }
    if showsWindows {
      lines += builder.windows(
        of: account.name, entry: entry, isAsking: quotas.asking.contains(account.id),
        display: quotas.display)
    }
    if let step { lines += self.lines(of: step, for: account) }
    if account.usageURL != nil {
      lines.append(InspectorLine(.link(QuotasWording.seeOnline, .openUsagePage(account.id))))
    }
    return lines
  }

  private func lines(of step: QuotaSignIn.Step, for account: QuotaModel.Account) -> [InspectorLine]
  {
    let (id, name) = (account.id, account.name)
    let again = InspectorLine(.button(QuotasWording.signInAgain, .signIn(id)))
    switch step {
    case .offer:
      return [InspectorLine(.button(QuotasWording.signIn, .signIn(id)))]
    case .progress(.running):
      return [
        .caption(QuotasWording.signingIn(to: name)),
        InspectorLine(.button(QuotasWording.cancel, .cancelSignIn(id))),
      ]
    case .progress(.otherAccount(let expected, let actual, let detail, _, _)):
      let said = QuotasWording.otherAccount(
        name, actual: AgentSignInProgress.label(of: actual), expected: expected.label)
      var lines: [InspectorLine] = [.caption(said, tone: .primary)]
      if let detail { lines.append(.caption(detail)) }
      lines.append(again)
      lines.append(InspectorLine(.button(QuotasWording.keepAccount, .keepAccount(id))))
      return lines
    case .progress(.sameAccount(let other)):
      return [.caption(QuotasWording.sameAccount(name, as: other), tone: .primary), again]
    case .progress(.failed(let detail, _)):
      var lines: [InspectorLine] = []
      if let detail { lines.append(.caption(detail)) }
      lines.append(InspectorLine(.button(QuotasWording.signIn, .signIn(id))))
      return lines
    }
  }

  private func total(of usage: UsageModel, locale: Locale) -> [InspectorLine] {
    let estimates = usage.quotas.accounts.compactMap { usage.accountCosts[$0.id] }
    let priced = estimates.filter(\.hasPrice)
    let sum = priced.reduce(Decimal(0)) { $0 + $1.total }
    var lines: [InspectorLine] = [
      .value(
        QuotasWording.total,
        priced.isEmpty ? "—" : UsagePresentation.cost(sum, locale: locale)),
      .caption(QuotasWording.costHelp),
    ]
    if estimates.contains(where: { !$0.unpriced.isEmpty }) {
      lines.append(.caption(UsagePresentation.unpricedModelsLeftOut(locale: locale)))
    }
    if let note = UsagePresentation.conversionNote(CostConversion.current, locale: locale) {
      lines.append(.caption(note))
    }
    return lines
  }

  // MARK: - Its commands

  /// The address the command opens, for the window to show; everything else is done here.
  public func perform(_ command: InspectorCommand) -> URL? {
    switch command {
    case .openUsagePage(let id):
      return model.usage?.quotas.accounts.first { $0.id == id }?.usageURL
    case .signIn(let id): model.signIn(agent: AgentProviderID(id))
    case .cancelSignIn(let id): model.cancelSignIn(agent: AgentProviderID(id))
    case .keepAccount(let id): model.keepSignedInAccount(of: AgentProviderID(id))
    case .toggle, .copyNotes, .retryNotes, .revealNotes, .retryTickets: break
    }
    return nil
  }
}
