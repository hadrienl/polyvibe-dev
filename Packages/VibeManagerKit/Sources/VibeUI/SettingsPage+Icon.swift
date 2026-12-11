import SwiftUI
import VibePresentation

extension SettingsPage {
  /// The colour of the square behind the symbol, as System Settings draws its own.
  var tint: Color {
    switch self {
    case .general, .updates: .gray
    case .conversation: .blue
    case .sessionAppearance: .pink
    case .requests, .avatars, .alertSounds: .red
    case .agent: .orange
    case .endpoint: .indigo
    case .newEndpoint, .newAccount: .secondary
    case .webView: .cyan
    case .coordination: .teal
    case .backupAccounts: .mint
    case .worktrees: .brown
    case .companion: .indigo
    case .templates: .purple
    case .dictation: .red
    case .tickets, .ticketResolvers: .orange
    case .archiveRules: .green
    case .privacy: .blue
    }
  }
}

/// The square icon of a page, a white symbol on a colour, as the sidebar of System Settings.
struct SettingsPageIcon: View {
  let symbolName: String
  let tint: Color

  var body: some View {
    Image(systemName: symbolName)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: 20, height: 20)
      .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tint.gradient))
      .accessibilityHidden(true)
  }
}
