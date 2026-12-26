import Foundation
import VibeApplication
import VibeDomain

/// Open Quickly as the window of Windows and Linux draws it (#497): the Mac's `QuickOpenPanel`,
/// read as one value. Only the rows that fit are in it — the list moves with the selection — so
/// that a store of hundreds of sessions costs what ten rows cost.
public struct QuickOpenForm: Equatable {
  public struct Row: Equatable, Identifiable {
    /// Its place on screen: the words of a row change, the row stays.
    public let id: Int
    public let sessionID: SessionID
    public let name: String
    /// "In Progress · Needs Input", and "Archived" before it.
    public let state: String
    public let reason: String?
    public let isSelected: Bool
    public let accessibilityLabel: String
    /// Its badge, as the sidebar draws it (#881).
    public let colorHex: String
    public let symbolName: String
    public let iconID: SessionIconID?
    public let monogram: String
  }

  public static let visibleRows = 10
  /// How far Page Up and Page Down go.
  public static let page = visibleRows - 1

  // What is typed is not here: the field has it, and the model.

  /// "Recent", over the latest sessions.
  public let header: String?
  public let rows: [Row]
  /// "3 of 120", while the rows do not all fit.
  public let position: String?
  /// Said when what was typed matches nothing.
  public let notice: String?
  public let indexing: String?
  public let help: String?

  @MainActor
  public init(_ model: AppModel) {
    let palette = model.quickOpen
    let results = palette.results
    let selected = palette.selectedIndex
    header = results.first?.rank == .recent ? Self.recent : nil
    // The selection in the middle, except at both ends.
    let first = max(
      0, min(selected - Self.visibleRows / 2, results.count - Self.visibleRows))
    let shown = results.indices.dropFirst(first).prefix(Self.visibleRows)
    let wanted = Set(shown.map { results[$0].sessionID })
    let sessions = Dictionary(
      model.sessions.lazy.filter { wanted.contains($0.id) }.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first })
    rows = shown.compactMap { position in
      let result = results[position]
      guard let session = sessions[result.sessionID] else { return nil }
      let state = Self.state(of: session, in: model)
      let appearance = model.displayedAppearance(of: session)
      return Row(
        id: position - shown.startIndex, sessionID: session.id, name: session.name,
        state: (result.isArchived ? [QuickOpenPresentation.archivedLabel, state] : [state])
          .joined(separator: " · "),
        reason: QuickOpenPresentation.reason(result.reason), isSelected: position == selected,
        accessibilityLabel: QuickOpenPresentation.spokenRow(
          title: session.name, state: state, reason: result.reason, isArchived: result.isArchived,
          position: position + 1, count: results.count),
        colorHex: appearance.colorHex, symbolName: appearance.symbolName,
        iconID: appearance.iconID, monogram: SidebarPresentation.monogram(of: session.name))
    }
    position =
      results.count > Self.visibleRows
      ? String(
        localized: "\(selected + 1) of \(results.count)", bundle: .module,
        comment: "A result's position in Open Quickly, then how many there are.") : nil
    if results.isEmpty, let answer = palette.answer, !answer.query.isEmpty {
      notice =
        answer.unmatchedResource.flatMap(QuickOpenPresentation.unused)
        ?? QuickOpenPresentation.noSessionMatch(answer.query.text)
    } else {
      notice = nil
    }
    // By twentieths: said journal by journal, it drew the window again five hundred times.
    indexing = palette.indexing.map {
      let step = max(1, $0.total / 20)
      return QuickOpenPresentation.indexing(done: $0.done / step * step, total: $0.total)
    }
    let showsHelp = palette.answer?.query.isEmpty != false || results.isEmpty
    help = showsHelp ? QuickOpenPresentation.formats : nil
  }

  /// Its task status, and what its agent is doing while it runs.
  @MainActor
  private static func state(of session: WorkSession, in model: AppModel) -> String {
    var parts = [String(localized: session.taskStatus.label)]
    if session.status == .active {
      parts.append(String(localized: model.statusPresentation(for: session).label))
    }
    return parts.joined(separator: " · ")
  }

  public static var title: String {
    String(
      localized: "Open Quickly", bundle: .module,
      comment: "The name of the palette that finds a session, for VoiceOver.")
  }

  public static var placeholder: String {
    String(
      localized: "Ticket, pull or merge request URL, branch, folder or title", bundle: .module,
      comment: "The placeholder of Open Quickly's field.")
  }

  private static var recent: String {
    String(
      localized: "Recent", bundle: .module,
      comment: "The header of the latest sessions in Open Quickly.")
  }
}

extension AppModel {
  // The commands of Open Quickly, for the views outside this package (#497).

  public func typeQuickOpen(_ text: String) { quickOpen.setText(text) }

  /// The arrows move through the list while the keyboard stays in the field: the row reached is
  /// said, nothing else would say it.
  public func moveQuickOpen(by offset: Int) {
    let before = quickOpen.selectedIndex
    quickOpen.moveSelection(by: offset)
    guard quickOpen.selectedIndex != before,
      let row = QuickOpenForm(self).rows.first(where: \.isSelected)
    else { return }
    Announcer.announce(row.accessibilityLabel)
  }

  public func openQuickOpen(_ id: SessionID) {
    quickOpen.select(.session(id))
    openQuickOpenSelection()
  }

  public func closeQuickOpen() { quickOpen.dismiss(restoringFocus: true) }
}
