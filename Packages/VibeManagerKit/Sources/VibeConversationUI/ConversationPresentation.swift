import SwiftUI
import VibeApplication
import VibeDomain
import VibePresentation

extension ConversationThemesModel {
  /// The themes as the Mac reads them (#492): its fonts, and VoiceOver.
  public convenience init(
    library: any ConversationThemeLibrary = InMemoryConversationThemeLibrary(),
    generators: (any ThemeGeneratorResolving)? = nil, fonts: (any ThemeFontResolving)? = nil,
    images: (any ThemeImageStoring)? = nil,
    pictureAgents: (any AvatarGeneratorResolving)? = nil, diagnostics: Diagnostics = .disabled,
    language: String = Locale.preferredLanguages.first ?? "en"
  ) {
    self.init(
      library: library, generators: generators, fonts: fonts, images: images,
      pictureAgents: pictureAgents, diagnostics: diagnostics, language: language,
      isFontInstalled: { ConversationFonts.isInstalled($0) },
      fontsDidChange: { ConversationFonts.familiesDidChange() },
      announce: { AccessibilityNotification.Announcement(String(localized: $0)).post() })
  }
}

extension ConversationWorkspace {
  /// The conversations as the Mac's views draw them (#492): each model measures its bookmarks as
  /// its text is drawn, and the Markdown parsed goes with the last model that held it.
  public convenience init(
    follow: FollowConversation? = nil,
    store: any ConversationAppearanceStore = InMemoryConversationAppearanceStore(),
    agents: (any AgentProviderResolving)? = nil,
    themes: ConversationThemesModel = ConversationThemesModel(),
    commands: AgentCommandCatalog = AgentCommandCatalog(),
    bookmarks: any ConversationBookmarkStore = NoConversationBookmarks()
  ) {
    self.init(
      follow: follow, store: store, agents: agents, themes: themes, commands: commands,
      bookmarks: bookmarks, makeModel: { ConversationModel(sessionID: $0) },
      releaseSaid: { MarkdownCache.shared.removeAll() })
  }
}
