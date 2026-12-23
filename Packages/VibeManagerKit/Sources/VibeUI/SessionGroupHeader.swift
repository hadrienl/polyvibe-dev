import AppKit
import SwiftUI
import VibeApplication
import VibeConversationUI
import VibeDomain

/// The header of a group of the sidebar: its folder, how many sessions it holds and the most
/// pressing of their states — all readable with the group folded (#27).
struct SessionGroupHeader: View {
  let model: AppModel
  let group: SessionGroup
  /// A header is being dragged over the list: its + stays hidden (#106).
  var isDragging = false
  /// What the header carries when it is dragged to move its group; `nil` when it cannot move.
  var startDrag: (() -> NSItemProvider)? = nil
  @State private var isRenaming = false
  @State var isHovering = false
  @State private var actionReveal: CGFloat = 0
  @State private var chevronExpansion: CGFloat?
  private static let animationFrames = 8
  private static let animationDuration = Double(animationFrames) * 0.016
  @State private var name = ""
  @FocusState private var isNameFocused: Bool
  @FocusState private var isDisclosureFocused: Bool
  @State private var isUsageFocused = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if let startDrag {
      // A drag takes the pointer without a hover ending: the + would stay, in the drag's image
      // and on the header once dropped.
      header.onDrag {
        isHovering = false
        return startDrag()
      }
    } else {
      header
    }
  }

  /// Hovering and the open popover share one state for the whole trailing control group.
  private var showsActions: Bool {
    let isUsagePresented = group.id.map { model.usage?.presentedFolder == $0 } ?? false
    return (isHovering || isUsagePresented || isDisclosureFocused || isUsageFocused) && !isDragging
      && !isRenaming
  }

  @ViewBuilder
  private var header: some View {
    let summary = model.summary(of: group)
    let isExpanded = model.isExpanded(group)
    let containsSelection =
      !isExpanded && group.sessions.contains { $0.id == model.selectedSessionID }
    let newSession = model.newSessionAvailability(in: group, isRenaming: isRenaming)
    // Both endpoints must be numeric: SwiftUI cannot interpolate a width from 0 to nil.
    let actionCount =
      1 + (group.id != nil && model.usage != nil ? 1 : 0)
      + (group.id != nil && newSession.isShown ? 1 : 0)
    let actionsWidth = CGFloat(actionCount * 26)
    HStack(spacing: 6) {
      badge.allowsHitTesting(false)
      if isRenaming {
        TextField(text: $name) {
          Text("Group name", bundle: .module, comment: "The field that renames a group.")
        }
        .textFieldStyle(.roundedBorder)
        .focused($isNameFocused)
        // Once the field exists: asked for in the update that inserts it, the focus is dropped.
        .task { isNameFocused = true }
        .onSubmit(commitRename)
        .onExitCommand { isRenaming = false }
        .onChange(of: isNameFocused) { _, isFocused in
          if !isFocused, isRenaming { commitRename() }
        }
      } else {
        title
          .foregroundStyle(Color.primary)
          .allowsHitTesting(false)
      }
      if group.isMissing {
        Image(systemName: "questionmark.folder")
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      HStack(spacing: 0) {
        Text(verbatim: "\(model.count(of: group))")
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .frame(minWidth: 20, minHeight: 20)
          .contentShape(Rectangle())
          // Its tooltip's hover takes the click from the row's button behind: toggle here too,
          // on the click that activates the window as well, as that button does.
          .onTapGesture {
            if !isRenaming, model.canFold { toggleGroup() }
          }
          .modifier(TakesActivatingClick())
          .instantTooltip(countHelp)
        HStack(spacing: 6) {
          if let folder = group.id, let usage = model.usage {
            FolderUsageButton(
              model: model, usage: usage, folder: folder, title: group.title,
              isVisible: showsActions, focusChanged: { isUsageFocused = $0 })
          }
          if group.id != nil, newSession.isShown {
            newSessionButton(newSession)
          }
          disclosure(isExpanded: isExpanded)
        }
        .padding(.leading, 6)
        .fixedSize(horizontal: true, vertical: false)
        .frame(width: actionsWidth * actionReveal, alignment: .trailing)
        .opacity(actionReveal)
        .allowsHitTesting(showsActions)
        .clipped()
      }
      .task(id: showsActions) {
        await revealActions(showsActions)
      }
      if let headline = summary.headline {
        Image(systemName: headline.symbolName)
          .foregroundStyle(tint(headline.severity))
          .instantTooltip(Text(headline.label))
      }
    }
    .font(.subheadline.weight(.semibold))
    .lineLimit(1)
    .background {
      // A full-width tap target behind the controls restores the native header's click
      // behaviour. Foreground buttons and the rename field keep their own hit targets.
      Button {
        toggleGroup()
      } label: {
        Color.clear.contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(isRenaming || !model.canFold)
      .focusable(false)
      .accessibilityLabel(
        Text(
          isExpanded
            ? LocalizedStringResource("Collapse Group", bundle: .module)
            : LocalizedStringResource("Expand Group", bundle: .module))
      )
      .accessibilityIdentifier("session-group-toggle")
    }
    .instantTooltip(helpText)
    .onHover { isHovering = $0 }
    .contextMenu { menu(isExpanded: isExpanded) }
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isHeader)
    .accessibilityIdentifier("session-group-header")
    .accessibilityLabel(
      SessionGroupStatus.accessibilityLabel(
        for: group, count: model.count(of: group), summary: summary, isExpanded: isExpanded,
        containsSelection: containsSelection)
    )
    .accessibilityAction(
      named: isExpanded
        ? Text("Collapse", bundle: .module, comment: "Folds a group of the sidebar.")
        : Text("Expand", bundle: .module, comment: "Unfolds a group of the sidebar.")
    ) {
      toggleGroup()
    }
    .accessibilityAction(named: Text("Rename", bundle: .module, comment: "Renames a group.")) {
      beginRename()
    }
    // Dragging the header, without the drag (#44).
    .accessibilityActions {
      if let folder = group.id, let usage = model.usage {
        Button(LocalizedStringResource("Folder usage", bundle: .module)) {
          usage.presentedFolder = folder
        }
      }
      if newSession.isEnabled {
        Button {
          model.beginNewSession(in: group)
        } label: {
          Text("New Session in This Folder", bundle: .module)
        }
      }
      if model.canMoveGroup(group, by: -1) {
        Button {
          Task { await model.moveGroup(group, by: -1) }
        } label: {
          Text("Move Group Up", bundle: .module)
        }
      }
      if model.canMoveGroup(group, by: 1) {
        Button {
          Task { await model.moveGroup(group, by: 1) }
        } label: {
          Text("Move Group Down", bundle: .module)
        }
      }
    }
  }

  /// Sidebar section headers can discard SwiftUI animation transactions when AppKit
  /// rehosts them. Drive the short reveal with actual intermediate layout values instead.
  /// Cancellation starts the reverse transition at its current position on a quick mouseout.
  @MainActor
  private func revealActions(_ shown: Bool) async {
    let target: CGFloat = shown ? 1 : 0
    guard !reduceMotion else {
      actionReveal = target
      return
    }
    await animateHeader(from: actionReveal, to: target) { actionReveal = $0 }
  }

  @MainActor
  private func animateChevron(_ expanded: Bool) async {
    let target: CGFloat = expanded ? 1 : 0
    guard let start = chevronExpansion, !reduceMotion else {
      chevronExpansion = target
      return
    }
    await animateHeader(from: start, to: target) { chevronExpansion = $0 }
  }

  /// One timing and easing curve for both the controls and the disclosure chevron.
  @MainActor
  private func animateHeader(
    from start: CGFloat, to target: CGFloat, update: (CGFloat) -> Void
  ) async {
    guard start != target else { return }
    for frame in 1...Self.animationFrames {
      do {
        try await Task.sleep(for: .milliseconds(16))
      } catch {
        return
      }
      let fraction = CGFloat(frame) / CGFloat(Self.animationFrames)
      let eased = fraction * fraction * (3 - 2 * fraction)
      update(start + (target - start) * eased)
    }
  }

  /// Match the short header transition, scoped to this fold action.
  /// Do not add a blanket animation to list updates (archives, search or incoming activity).
  private func toggleGroup() {
    withAnimation(reduceMotion ? nil : .easeInOut(duration: Self.animationDuration)) {
      model.setExpanded(!model.isExpanded(group), group: group)
    }
  }

  private var countHelp: Text {
    let count = model.count(of: group)
    switch model.filter.column {
    case .todo:
      return Text("\(count) to-do sessions in this folder", bundle: .module)
    case .doing:
      return Text("\(count) in-progress sessions in this folder", bundle: .module)
    case .waiting:
      return Text("\(count) waiting sessions in this folder", bundle: .module)
    case .done:
      return Text("\(count) done sessions in this folder", bundle: .module)
    case .archived:
      return Text("\(count) archived sessions in this folder", bundle: .module)
    }
  }

  /// Fixed geometry at rest, on hover and during the popover. The native Section chevron
  /// cannot be used here: AppKit removes it on mouseout even while our popover is attached.
  private func disclosure(isExpanded: Bool) -> some View {
    let label =
      isExpanded
      ? LocalizedStringResource("Collapse Group", bundle: .module)
      : LocalizedStringResource("Expand Group", bundle: .module)
    return Button {
      toggleGroup()
    } label: {
      Image(systemName: "chevron.right")
        .rotationEffect(.degrees(Double(chevronExpansion ?? (isExpanded ? 1 : 0)) * 90))
        .transaction { $0.animation = nil }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .task(id: isExpanded) { await animateChevron(isExpanded) }
    .focused($isDisclosureFocused)
    .opacity(showsActions ? 1 : 0)
    .allowsHitTesting(showsActions && model.canFold)
    .accessibilityLabel(Text(label))
    .accessibilityHidden(false)
    .accessibilityIdentifier("session-group-disclosure")
    .instantTooltip(Text(label))
  }

  /// Never `.disabled`: the help tag of a disabled control does not show, and it is what says why
  /// nothing happens. VoiceOver has the header's action instead.
  private func newSessionButton(_ newSession: GroupNewSession) -> some View {
    Button {
      model.beginNewSession(in: group)
    } label: {
      // On the image: a borderless button tints its label with its own style.
      Image(systemName: "plus")
        .foregroundStyle(
          newSession.isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary)
        )
        // At least 20 points to click (#229).
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .instantTooltip(newSessionHelp(newSession))
    .accessibilityHidden(true)
  }

  private func newSessionHelp(_ newSession: GroupNewSession) -> Text {
    switch newSession {
    case .disabled(.folderMissing):
      return Text(
        "Folder not found: \(group.displayPath)", bundle: .module,
        comment: "The help tag of the + of a group whose folder was moved or deleted.")
    case .disabled(.creationUnavailable):
      return Text(
        "No agent available to create a session", bundle: .module,
        comment: "The help tag of the + of a group when no session can be created.")
    case .hidden, .enabled:
      return Text(
        "New Session in “\(group.title)”\n\(group.displayPath)", bundle: .module,
        comment: "The help tag of the + of a group: its name, then its folder's path.")
    }
  }

  @ViewBuilder
  private var badge: some View {
    // The icon of the first session that has one, so the group wears its project's icon.
    if let appearance = group.sessions.lazy.map(model.displayedAppearance(of:))
      .first(where: { $0.iconID != nil }),
      let icon = model.icons.image(for: appearance.iconID)
    {
      SessionBadge(appearance: appearance, icon: icon, size: 16)
    } else {
      Image(systemName: group.id == nil ? "tray" : "folder")
        .foregroundStyle(.secondary)
        .frame(width: 16, height: 16)
    }
  }

  @ViewBuilder
  private var title: some View {
    if group.id == nil {
      Text(
        "No Folder", bundle: .module,
        comment: "The group of the sessions that have no working folder.")
    } else {
      Text(verbatim: group.title)
    }
  }

  private var helpText: Text {
    guard group.id != nil else {
      return Text(
        "No Folder", bundle: .module,
        comment: "The group of the sessions that have no working folder.")
    }
    guard group.isMissing else { return Text(verbatim: group.displayPath) }
    return Text(
      "\(group.displayPath) — Folder not found", bundle: .module,
      comment: "The help tag of a group whose working folder was moved or deleted.")
  }

  @ViewBuilder
  private func menu(isExpanded: Bool) -> some View {
    if group.id != nil {
      Button(LocalizedStringResource("New Session in This Folder", bundle: .module)) {
        model.beginNewSession(in: group)
      }
      .disabled(!model.newSessionAvailability(in: group).isEnabled)
      Divider()
      Button(LocalizedStringResource("Rename Group…", bundle: .module)) { beginRename() }
      if group.isRenamed {
        Button(LocalizedStringResource("Use Folder Name", bundle: .module)) {
          Task { await model.rename(group, to: "") }
        }
      }
    }
    Button(
      isExpanded
        ? LocalizedStringResource("Collapse Group", bundle: .module)
        : LocalizedStringResource("Expand Group", bundle: .module)
    ) {
      toggleGroup()
    }
    .disabled(!model.canFold)
    if group.id != nil, model.canReorder {
      Divider()
      Button(LocalizedStringResource("Move Group Up", bundle: .module)) {
        Task { await model.moveGroup(group, by: -1) }
      }
      .disabled(!model.canMoveGroup(group, by: -1))
      Button(LocalizedStringResource("Move Group Down", bundle: .module)) {
        Task { await model.moveGroup(group, by: 1) }
      }
      .disabled(!model.canMoveGroup(group, by: 1))
    }
    if let folder = group.id {
      Divider()
      Button(LocalizedStringResource("Reveal in Finder", bundle: .module)) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)])
      }
      .disabled(group.isMissing)
    }
  }

  private func beginRename() {
    guard group.id != nil else { return }
    name = group.title
    isRenaming = true
    isNameFocused = true
  }

  /// Return keeps the name; a name left empty gives the group back its folder's.
  private func commitRename() {
    guard isRenaming else { return }
    isRenaming = false
    let name = name
    guard FolderLabel.normalized(name) != group.customName else { return }
    Task { await model.rename(group, to: name == group.folderName ? "" : name) }
  }

  private func tint(_ severity: SessionStatusSeverity) -> Color {
    switch severity {
    case .normal: return .secondary
    case .active: return .accentColor
    case .attention: return .orange
    case .error: return .red
    }
  }
}

/// A gesture that takes the click activating its window too (macOS 15 on), as a button does.
private struct TakesActivatingClick: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 15, *) {
      content.allowsWindowActivationEvents(true)
    } else {
      content
    }
  }
}
