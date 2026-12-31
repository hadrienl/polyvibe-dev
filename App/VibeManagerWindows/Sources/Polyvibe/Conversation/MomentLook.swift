#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeConversationDocument
  import VibeDomain

  /// How a key moment shows on Windows and Linux (#903): its icon, its colour, its words, as the
  /// Mac's `MomentPresentation` says them.
  @MainActor
  enum MomentLook {
    static func symbol(of kind: ConversationMomentKind) -> Symbol {
      switch kind {
      case .bookmark: .bookmark
      case .message: .conversation
      case .git: .commit
      case .forge: .branch
      case .tests: .done
      case .question: .question
      case .incident: .warning
      }
    }

    static func symbol(of moment: ConversationMoment) -> Symbol {
      switch moment.detail {
      case .bookmark: .bookmark
      case .message: .conversation
      case .commit: .commit
      case .push: .send
      case .branch: .branch
      case .worktree: .folder
      case .created(.issue, _): .ticket
      case .created, .merged: .branch
      case .tests: moment.isFailure ? .failed : .done
      case .question: .question
      case .plan: .list
      case .error, .interrupted: .warning
      }
    }

    /// The accent, the success and the failure come from the theme; the others are the same in
    /// every one, light or dark.
    static func color(of kind: ConversationMomentKind, theme: ConversationTheme) -> ThemeColor {
      switch kind {
      case .bookmark: theme.accent
      case .message: theme.isDark ? "#8583FF" : "#5856D6"
      case .git: theme.isDark ? "#FF9F0A" : "#C2410C"
      case .forge: theme.isDark ? "#C77DFF" : "#9333EA"
      case .tests: theme.success
      case .question: theme.isDark ? "#40C8E0" : "#0E7490"
      case .incident: theme.isDark ? "#FFD60A" : "#A16207"
      }
    }

    static func color(of moment: ConversationMoment, theme: ConversationTheme) -> ThemeColor {
      moment.isFailure ? theme.failure : color(of: moment.kind, theme: theme)
    }

    // MARK: - Words

    static var filters: String {
      String(localized: "Moment kinds shown", bundle: .target("VibeConversationUI"))
    }
    static var showAll: String {
      String(localized: "Show All", bundle: .target("VibeConversationUI"))
    }
    static var addBookmark: String {
      String(localized: "Add a Bookmark", bundle: .target("VibeConversationUI"))
    }
    static var removeBookmark: String {
      String(localized: "Remove the Bookmark", bundle: .target("VibeConversationUI"))
    }

    /// The button back to the end of the conversation, by the messages not seen (#913).
    static func wayToEnd(_ unseen: Int) -> String {
      unseen > 0
        ? String(localized: "\(unseen) new messages", bundle: .target("VibeConversationUI"))
        : String(localized: "Scroll to Bottom", bundle: .target("VibeConversationUI"))
    }

    static var runCommand: String {
      String(localized: "Run the command in the session", bundle: .target("VibeConversationUI"))
    }

    static func name(of kind: ConversationMomentKind) -> String {
      switch kind {
      case .bookmark: String(localized: "Bookmarks", bundle: .target("VibeConversationUI"))
      case .message: String(localized: "Your messages", bundle: .target("VibeConversationUI"))
      case .git: "Git"
      case .forge:
        String(localized: "Tickets and Pull Requests", bundle: .target("VibeConversationUI"))
      case .tests: String(localized: "Tests", bundle: .target("VibeConversationUI"))
      case .question: String(localized: "Questions", bundle: .target("VibeConversationUI"))
      case .incident: String(localized: "Incidents", bundle: .target("VibeConversationUI"))
      }
    }

    static func name(of filter: ConversationOverviewDriver.Filter) -> String {
      filter.count > 0
        ? "\(name(of: filter.kind)) (\(filter.count.formatted(.number.locale(.interface))))"
        : name(of: filter.kind)
    }

    /// Who wrote a message, or the kind of what happened; and when.
    static func heading(of item: OverviewPreview.Item) -> String {
      let who =
        switch item.author {
        case .user: String(localized: "You", bundle: .target("VibeConversationUI"))
        case .agent(let name) where !name.isEmpty: name
        case .application: "Polyvibe"
        case .coordinator(let name):
          String(localized: "Coordinator “\(name)”", bundle: .target("VibeConversationUI"))
        case .agent, nil: name(of: item.moment.kind)
        }
      guard let date = item.moment.date else { return who }
      // The day too, for another day's.
      let day: Date.FormatStyle.DateStyle =
        Calendar.current.isDateInToday(date) ? .omitted : .abbreviated
      let style = Date.FormatStyle(date: day, time: .shortened, locale: .interface)
      return "\(who) · \(date.formatted(style))"
    }

    /// What happened, on one line: for a bookmark or a message, the start of its message.
    static func label(of item: OverviewPreview.Item) -> String {
      switch item.moment.detail {
      case .bookmark, .message: item.excerpt
      case .commit(let subject?):
        String(localized: "Commit “\(subject)”", bundle: .target("VibeConversationUI"))
      case .commit(nil): String(localized: "Commit", bundle: .target("VibeConversationUI"))
      case .push(let branch?):
        String(localized: "Pushed to \(branch)", bundle: .target("VibeConversationUI"))
      case .push(nil): String(localized: "Pushed", bundle: .target("VibeConversationUI"))
      case .branch(let name):
        String(localized: "Branch \(name) created", bundle: .target("VibeConversationUI"))
      case .worktree(let path): worktree(URL(fileURLWithPath: path).lastPathComponent)
      case .created(.issue, let label?):
        String(localized: "Issue \(label) created", bundle: .target("VibeConversationUI"))
      case .created(.issue, nil):
        String(localized: "Issue created", bundle: .target("VibeConversationUI"))
      case .created(_, let label?):
        String(localized: "Pull request \(label) opened", bundle: .target("VibeConversationUI"))
      case .created(_, nil):
        String(localized: "Pull request opened", bundle: .target("VibeConversationUI"))
      case .merged(let label?):
        String(localized: "Pull request \(label) merged", bundle: .target("VibeConversationUI"))
      case .merged(nil):
        String(localized: "Pull request merged", bundle: .target("VibeConversationUI"))
      case .tests(let outcome) where outcome.failed > 0:
        String(
          localized: "\(outcome.failed) of \(outcome.total) failed",
          bundle: .target("VibeConversationUI"))
      case .tests(let outcome):
        String(localized: "\(outcome.total) passed", bundle: .target("VibeConversationUI"))
      case .question(let question, _):
        oneLine(question) ?? String(localized: "Question", bundle: .target("VibeConversationUI"))
      case .plan(let title):
        oneLine(title) ?? String(localized: "Plan", bundle: .target("VibeConversationUI"))
      case .error(let text): oneLine(text) ?? ""
      case .interrupted:
        String(localized: "Turn interrupted", bundle: .target("VibeConversationUI"))
      }
    }

    private static func worktree(_ name: String) -> String {
      String(localized: "Worktree \(name) created", bundle: .target("VibeConversationUI"))
    }

    /// What the user answered a question.
    static func answer(of item: OverviewPreview.Item) -> String? {
      guard case .question(_, let answer?) = item.moment.detail else { return nil }
      return String(localized: "Answer: \(answer)", bundle: .target("VibeConversationUI"))
    }

    /// What a screen reader says of a moment brought up.
    static func description(of item: OverviewPreview.Item) -> String {
      ([heading(of: item), label(of: item)] + [answer(of: item)].compactMap { $0 })
        .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func oneLine(_ text: String?) -> String? {
      guard let text else { return nil }
      let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        .trimmingCharacters(in: .whitespaces)
      guard !flat.isEmpty else { return nil }
      return flat.count > 140 ? String(flat.prefix(139)) + "…" : flat
    }
  }
#endif
