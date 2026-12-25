import Foundation
import VibeApplication
import VibeDomain

/// What Open Quickly says, decided without a view so that it can be tested (#37).
public enum QuickOpenPresentation {
  /// Why a session is listed, in words, on the second line of its row.
  public static func reason(_ reason: QuickOpenReason) -> String? {
    switch reason {
    case .resource(let kind, let label, let context, let involvement):
      let resource = described(kind: kind, label: label, context: context, involvement: involvement)
      var parts = [ResourceNaming.spokenName(resource), context].compactMap { $0 }
      if involvement != nil { parts.append(ResourceNaming.involvement(resource)) }
      return parts.joined(separator: " · ")
    case .title:
      return String(
        localized: "Title", bundle: .module,
        comment: "Why a session is listed in Open Quickly: its title matches.")
    case .folder(let path):
      return String(
        localized: "Folder \(abbreviated(path))", bundle: .module,
        comment: "Why a session is listed in Open Quickly: a folder's path.")
    case .summary(let excerpt):
      return String(
        localized: "Summary: \(excerpt)", bundle: .module,
        comment: "Why a session is listed in Open Quickly: a piece of its summary.")
    case .notes(let excerpt):
      return String(
        localized: "Notes: \(excerpt)", bundle: .module,
        comment: "Why a session is listed in Open Quickly: a piece of its notes.")
    case .recent:
      return nil
    }
  }

  /// What VoiceOver reads for a reason: the resource named in full.
  static func spokenReason(_ reason: QuickOpenReason) -> String? {
    guard case .resource(let kind, let label, let context, let involvement) = reason else {
      return self.reason(reason)
    }
    let resource = described(kind: kind, label: label, context: context, involvement: involvement)
    guard involvement != nil else {
      return [ResourceNaming.spokenName(resource), context].compactMap { $0 }
        .joined(separator: ", ")
    }
    return ResourceNaming.spokenLabel(resource)
  }

  /// A resource the palette describes with the words of the Activity pane. A GitLab merge request
  /// is told by its `!`.
  private static func described(
    kind: SessionResource.Kind, label: String, context: String?,
    involvement: SessionResource.Involvement?
  ) -> SessionResource {
    SessionResource(
      key: label.hasPrefix("!") ? "gitlab:" : "", kind: kind, label: label, context: context,
      target: .folder(""), involvement: involvement ?? .viewed, firstSeenAt: .distantPast)
  }

  static func abbreviated(_ path: String) -> String {
    #if canImport(Darwin)
      (path as NSString).abbreviatingWithTildeInPath
    #else
      // Internal to Foundation outside Apple's platforms (#492): the same, by hand.
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
      return "~" + path.dropFirst(home.count)
    #endif
  }

  /// A whole row, for VoiceOver: "Quick open, In Progress, Pull request #62, o/r, created,
  /// archived, 2 of 5".
  package static func spokenRow(
    title: String, state: String, reason: QuickOpenReason, isArchived: Bool, position: Int,
    count: Int
  ) -> String {
    var parts = [title, state]
    if let reason = spokenReason(reason) { parts.append(reason) }
    if isArchived { parts.append(archivedLabel) }
    parts.append(
      String(
        localized: "\(position) of \(count)", bundle: .module,
        comment: "A result's position in Open Quickly, then how many there are."))
    return parts.joined(separator: ", ")
  }

  /// A tab's row, for VoiceOver: "Pull request #62, github.com, tab in Quick open, 6 of 7".
  package static func spokenTab(
    title: String, site: String, excerpt: String? = nil, session: String, position: Int, count: Int
  ) -> String {
    [
      title, site, excerpt,
      String(
        localized: "Tab in \(session)", bundle: .module,
        comment: "Said by VoiceOver for a web view's tab found by Open Quickly: its session's name."
      ),
      String(
        localized: "\(position) of \(count)", bundle: .module,
        comment: "A result's position in Open Quickly, then how many there are."),
    ].compactMap { $0 }.joined(separator: ", ")
  }

  package static var archivedLabel: String {
    String(
      localized: "Archived", bundle: .module,
      comment: "A tag on a session of Open Quickly that is archived.")
  }

  package static func countAnnouncement(_ count: Int) -> String {
    count == 0
      ? String(
        localized: "No results", bundle: .module,
        comment: "Said by VoiceOver when Open Quickly finds nothing.")
      : String(
        localized: "\(count) results", bundle: .module,
        comment: "Said by VoiceOver: how many sessions and tabs Open Quickly found.")
  }

  /// The empty state: what was typed matched nothing.
  package static func noMatch(_ text: String) -> String {
    String(
      localized: "No session or tab matches “\(text)”.", bundle: .module,
      comment: "Open Quickly found nothing for what was typed.")
  }

  /// The same where Open Quickly lists the sessions alone: Windows and Linux.
  package static func noSessionMatch(_ text: String) -> String {
    String(
      localized: "No session matches “\(text)”.", bundle: .module,
      comment: "Open Quickly found nothing for what was typed, among the sessions.")
  }

  /// A ticket or request understood, and used by no session.
  package static func unused(_ reason: QuickOpenReason) -> String? {
    guard case .resource(let kind, let label, let context, _) = reason else { return nil }
    let resource = described(kind: kind, label: label, context: context, involvement: nil)
    let name = [ResourceNaming.spokenName(resource), context].compactMap { $0 }.joined(
      separator: " · ")
    return String(
      localized: "No session used \(name).", bundle: .module,
      comment: "Open Quickly understood a ticket or request URL: its short name.")
  }

  /// What can be typed, under the recent sessions and when nothing matches.
  package static var formats: String {
    String(
      localized:
        "Type a ticket (#36, owner/repo#36), a pull or merge request URL, a branch, a folder or a title.",
      bundle: .module, comment: "The help of Open Quickly. Keep the examples as they are.")
  }

  package static func indexing(done: Int, total: Int) -> String {
    String(
      localized: "Reading journals… (\(done) of \(total))", bundle: .module,
      comment: "Open Quickly is still reading the sessions' journals at launch.")
  }
}
