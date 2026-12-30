import Foundation
import VibeApplication

/// The words of the accounts' quotas outside the Mac (#920): the Mac's own, which `VibeUI` says from
/// its own catalog, said from this module's.
@MainActor
enum QuotasWording {
  static var title: String {
    String(localized: "Quotas", bundle: .module)
  }

  static var noAccount: String {
    String(localized: "No account can tell its quota.", bundle: .module)
  }

  static var total: LocalizedStringResource {
    LocalizedStringResource("API equivalent · last 30 days", bundle: .module)
  }

  static var seeOnline: String {
    String(localized: "See usage online", bundle: .module)
  }

  static var signIn: String {
    String(localized: "Sign In", bundle: .module)
  }

  static var signInAgain: String {
    String(localized: "Sign In Again", bundle: .module)
  }

  static var cancel: String {
    String(localized: "Cancel", bundle: .module)
  }

  static var keepAccount: String {
    String(localized: "Keep This Account", bundle: .module)
  }

  static var costHelp: String {
    String(
      localized:
        "What the tokens of the sessions run in Polyvibe over the last thirty days would cost at public API prices.",
      bundle: .module)
  }

  /// “Quotas, one account blocked: Antigravity, Gemini Models”, “Quotas, 82 % used at most”.
  static func help(quotas: QuotaModel, gauge: QuotaGauge, now: Date, locale: Locale) -> String {
    let blocked = quotas.blocked(at: now)
    if !blocked.isEmpty {
      let names = blocked.map { account, windows in
        ([account.name] + windows.map { QuotaPresentation.name(of: $0, locale: locale) })
          .joined(separator: ", ")
      }.joined(separator: "; ")
      return String(
        localized: "Quotas, limit reached: \(names)", bundle: .module,
        comment: "Help of the Quotas button: the accounts and windows whose limit is reached.")
    }
    guard let used = gauge.usedFraction else {
      return String(
        localized: "Quotas, no figure yet", bundle: .module,
        comment: "Help of the Quotas button before any account answered.")
    }
    let window = QuotaWindow(id: "", kind: .weekly, usedFraction: used, resetsAt: nil)
    let share = QuotaPresentation.share(of: window, display: quotas.display, locale: locale)
    return String(
      localized: "Quotas, nearest limit: \(share)", bundle: .module,
      comment: "Help of the Quotas button: the share of the window nearest its limit.")
  }

  /// “≈ 127 € · 30 d”; without a session in Polyvibe over thirty days, or only models without a
  /// price, says so rather than a zero.
  static func cost(_ estimate: UsageCost.Estimate?, locale: Locale) -> String {
    guard let estimate else {
      return String(
        localized: "No session in 30 days", bundle: .module,
        comment:
          "An account without any session run in Polyvibe over the last thirty days: no cost to say."
      )
    }
    guard estimate.hasPrice else { return UsagePresentation.unknownPrice(locale: locale) }
    let amount = UsagePresentation.cost(estimate.total, locale: locale)
    return String(
      localized: "\(amount) · 30 d", bundle: .module,
      comment:
        "An account's API-equivalent cost over the last thirty days, such as “≈ 127 € · 30 d”.")
  }

  static func signingIn(to name: String) -> String {
    String(
      localized: "Signing in to \(name) in the browser…", bundle: .module,
      comment: "An agent's name.")
  }

  static func otherAccount(_ name: String, actual: String, expected: String) -> String {
    String(
      localized: "\(name) is now signed in to \(actual), not \(expected).", bundle: .module,
      comment: "An agent's name, then two email addresses.")
  }

  static func sameAccount(_ name: String, as other: String) -> String {
    String(
      localized: "\(name) is signed in to the same account as \(other).", bundle: .module,
      comment: "Two agents' names: an extra account of Claude Code or Codex, and another.")
  }
}
