import VibeApplication

extension ConversationTheme {
  /// The colour of a span's role in this theme, as the Mac's views take it (#495).
  public func color(_ role: ConversationTextRole) -> ThemeColor {
    switch role {
    case .text: return text
    case .secondary: return secondaryText
    case .accent: return accent
    case .bubbleText: return bubbleText
    case .codeText: return codeText
    case .keyword: return keyword
    case .string: return string
    case .comment: return comment
    case .number: return number
    case .type: return type
    case .function: return function
    case .added: return addedText
    case .removed: return removedText
    case .success: return success
    case .failure: return failure
    case .warning: return warning
    }
  }

  /// The band behind a paragraph.
  public func color(_ background: ConversationParagraphStyle.Background) -> ThemeColor {
    switch background {
    case .code: return codeBackground
    case .added: return addedBackground
    case .removed: return removedBackground
    case .bubble: return bubble
    case .surface: return surface
    case .warning: return warningBackground
    }
  }

  /// The theme of the conversation on Windows and Linux, light or dark as the system is. The
  /// themes the user picks on the Mac (#118) are not offered there yet.
  public static func desktop(isDark: Bool) -> ConversationTheme {
    isDark ? .systemDark : .systemLight
  }
}
