import SwiftUI
import VibeApplication

extension QuotaPresentation {
  static func color(for usedFraction: Double) -> Color {
    switch QuotaGauge.level(for: usedFraction) {
    case .normal: .green
    case .near: .orange
    case .reached: .red
    case .unknown: .secondary
    }
  }
}

/// One window of a quota: its name, a bar, its share and when it comes back.
struct QuotaWindowRow: View {
  let window: QuotaWindow
  let account: String
  let display: QuotaModel.Display
  let now: Date

  @Environment(\.locale) private var locale

  var body: some View {
    let hasReset = window.hasReset(at: now)
    VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .firstTextBaseline) {
        Text(verbatim: QuotaPresentation.name(of: window, locale: locale))
          .lineLimit(1)
        Spacer(minLength: 8)
        if !hasReset {
          Text(verbatim: QuotaPresentation.share(of: window, display: display, locale: locale))
            .monospacedDigit()
            .foregroundStyle(window.isExhausted ? Color.red : Color.primary)
        }
      }
      if !hasReset {
        QuotaBar(usedFraction: window.usedFraction, display: display)
      }
      if let reset = QuotaPresentation.reset(of: window, now: now, locale: locale) {
        Text(verbatim: reset)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      Text(
        verbatim: QuotaPresentation.spoken(
          window, account: account, display: display, now: now, locale: locale)))
  }
}

/// The share of a window as a bar, coloured by what was used whatever the display.
struct QuotaBar: View {
  let usedFraction: Double
  let display: QuotaModel.Display

  var body: some View {
    let shown = display == .used ? usedFraction : 1 - usedFraction
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.primary.opacity(0.12))
        Capsule()
          .fill(QuotaPresentation.color(for: usedFraction))
          .frame(width: max(0, min(1, shown)) * proxy.size.width)
      }
    }
    .frame(height: 5)
    .accessibilityHidden(true)
  }
}

/// An account's quota: its windows, or why it has none, and how old the figures are.
struct AccountQuotaSection: View {
  let account: String
  let entry: AccountQuotaService.Entry?
  let isAsking: Bool
  let display: QuotaModel.Display
  let now: Date
  var signIn: QuotaSignIn? = nil

  @Environment(\.locale) private var locale

  var body: some View {
    let isSignedOut = entry?.reading == .unavailable(.signedOut)
    let step = signIn?.step(isSignedOut: isSignedOut)
    VStack(alignment: .leading, spacing: 6) {
      switch entry?.reading {
      case .measured(let quota):
        ForEach(quota.windows, id: \.id) { window in
          QuotaWindowRow(window: window, account: account, display: display, now: now)
        }
        Text(verbatim: QuotaPresentation.age(of: quota.measuredAt, now: now, locale: locale))
          .font(.caption2)
          .foregroundStyle(.tertiary)
      case .unavailable(let reason):
        if QuotaSignIn.showsReason(reason, step: step) {
          Text(verbatim: QuotaPresentation.unavailable(reason, locale: locale))
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      case nil:
        if isAsking {
          HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Asking…", bundle: .module)
              .foregroundStyle(.secondary)
          }
        } else {
          Text(verbatim: "—").foregroundStyle(.secondary)
        }
      }
      if let signIn, let step {
        Group {
          switch step {
          case .offer:
            AgentSignInButton(model: signIn.model, agent: signIn.agent)
          case .progress(let progress):
            AgentSignInSteps(
              model: signIn.model, agent: signIn.agent, name: account, progress: progress,
              buttonAlignment: .leading)
          }
        }
        .font(.callout)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    // How a signed-out account is signed in again is asked before it is offered.
    .task(id: isSignedOut ? entry?.readAt : nil) {
      guard let signIn, isSignedOut, let readAt = entry?.readAt else { return }
      signIn.model.lookUpSignInRoute(of: signIn.agent, after: readAt)
    }
  }
}

/// Signing an account in again where its quota shows (#678): offered once it is signed out, as in
/// the settings.
@MainActor
struct QuotaSignIn {
  enum Step: Equatable {
    case offer
    case progress(AgentSignInProgress)
  }

  let model: AppModel
  let agent: AgentProviderID

  init(model: AppModel, account: String) {
    self.model = model
    agent = AgentProviderID(account)
  }

  func step(isSignedOut: Bool) -> Step? {
    switch model.signIns[agent] {
    // Under way, whatever the quota says meanwhile; or signed in, to an account the user may not
    // have meant: told with its quota.
    case .running?, .otherAccount?, .sameAccount?:
      return model.signIns[agent].map(Step.progress)
    case .failed(_, let at)? where isFailureCurrent(at):
      return model.signIns[agent].map(Step.progress)
    case .failed?, nil:
      // Not a key or a provider set outside the CLI, which a sign-in would replace (#419).
      guard isSignedOut, model.agentsSigningIn.contains(agent),
        model.signInRoutes[agent]?.route == .browser
      else { return nil }
      return .offer
    }
  }

  private func isFailureCurrent(_ at: Date) -> Bool {
    model.usage?.quotas.isSignInFailureCurrent(of: agent.rawValue, at: at) ?? true
  }

  /// The sign-in under way says it already, or why it failed.
  nonisolated static func showsReason(_ reason: QuotaUnavailability, step: Step?) -> Bool {
    guard reason == .signedOut, case .progress(let progress)? = step else { return true }
    if case .failed(nil, _) = progress { return true }
    return false
  }
}

extension View {
  /// What the quotas' popovers need to offer the sign-in. Closed, what they said of the accounts
  /// `shown` goes with them; a question stays until it is answered.
  func offersQuotaSignIn(_ model: AppModel, shown: @escaping () -> [String]) -> some View {
    task { await model.loadSigningAgents() }
      .onDisappear {
        for agent in shown().map({ AgentProviderID($0) }) {
          if case .sameAccount? = model.signIns[agent] { model.leaveSignIn(of: agent) }
        }
      }
  }
}
