import SwiftUI
import VibeApplication
import VibeDomain

/// A neutral ring: a project has neither a shared context window nor a spending limit.
struct FolderUsageButton: View {
  let model: AppModel
  let usage: UsageModel
  let folder: SessionFolderKey
  let title: String
  var isVisible = true
  var focusChanged: (Bool) -> Void = { _ in }
  @FocusState private var isFocused: Bool

  private var isPresented: Binding<Bool> {
    Binding(
      get: { usage.presentedFolder == folder },
      set: { shown in
        if shown {
          usage.presentedFolder = folder
        } else if usage.presentedFolder == folder {
          usage.presentedFolder = nil
        }
      })
  }

  var body: some View {
    Button {
      isPresented.wrappedValue.toggle()
    } label: {
      Image(systemName: "circle")
        .foregroundStyle(.secondary)
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .focused($isFocused)
    .onChange(of: isFocused) { _, focused in focusChanged(focused) }
    // Reserve the anchor even at rest. Hovering reveals it alongside the +, not before it.
    .opacity(isVisible || isFocused || isPresented.wrappedValue ? 1 : 0)
    .allowsHitTesting(isVisible || isFocused || isPresented.wrappedValue)
    .accessibilityHidden(false)
    .accessibilityLabel(Text("Folder usage", bundle: .module))
    .accessibilityValue(Text(verbatim: title))
    .accessibilityIdentifier("folder-usage-button")
    .instantTooltip(Text("Folder usage", bundle: .module))
    .popover(isPresented: isPresented, arrowEdge: .trailing) {
      FolderUsagePopover(model: model, usage: usage, folder: folder, title: title)
    }
    .onDisappear {
      focusChanged(false)
      if usage.presentedFolder == folder { usage.presentedFolder = nil }
    }
  }
}

struct FolderUsagePopover: View {
  let model: AppModel
  let usage: UsageModel
  let folder: SessionFolderKey
  let title: String

  var body: some View {
    FolderUsagePopoverLayout {
      VStack(alignment: .leading, spacing: 8) {
        Text(verbatim: title).font(.headline)
        Text(verbatim: folder.path)
          .font(.caption).foregroundStyle(.secondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Text("All time", bundle: .module).font(.subheadline)
        Text("Includes subfolders, worktrees, delegated and archived sessions.", bundle: .module)
          .font(.caption).foregroundStyle(.secondary)
        if let result = usage.folderUsage {
          FolderUsageContent(
            result: result, sessions: model.sessions,
            membership: usage.folderMembership ?? ProjectUsageMembership(),
            isTrackingEnabled: usage.isTrackingEnabled,
            hasTrackingGaps: usage.hasTrackingGaps,
            pricesFetchedAt: usage.pricesFetchedAt, agentNames: model.agentNames)
        } else {
          HStack {
            ProgressView().controlSize(.small)
            Text("Reading transcripts…", bundle: .module)
          }
        }
      }
    }
    .accessibilityIdentifier("folder-usage-popover")
    .onChange(of: model.sessions) { _, _ in usage.folderSessionsChanged() }
    .onDisappear {
      if usage.presentedFolder == folder { usage.presentedFolder = nil }
    }
  }
}

/// The session popover's figures without its context or account quotas: neither can be summed.
struct FolderUsageContent: View {
  let result: UsageOverview.Folder
  let sessions: [WorkSession]
  let membership: ProjectUsageMembership
  let isTrackingEnabled: Bool
  let hasTrackingGaps: Bool
  let pricesFetchedAt: Date?
  let agentNames: [String: String]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      UsageLine(
        label: Text("Sessions", bundle: .module),
        value: membership.ids.count.formatted())
      UsageLine(
        label: Text("Archived", bundle: .module),
        value: sessions.filter { membership.ids.contains($0.id) && $0.status == .archived }
          .count.formatted())
      if !result.missingUsage.isEmpty {
        Text("Some sessions have no recorded usage. The total may be incomplete.", bundle: .module)
          .font(.caption).foregroundStyle(Color.usageWarning)
      }
      if !membership.uncertain.isEmpty {
        Text(
          "Some session links are missing or cyclic. Their own folders are used.", bundle: .module
        )
        .font(.caption).foregroundStyle(Color.usageWarning)
      }
      if hasTrackingGaps {
        Text("Usage tracking was interrupted. Only recorded usage is included.", bundle: .module)
          .font(.caption).foregroundStyle(.secondary)
      }
      if !result.figures.total.hasReportedTokens, result.figures.total.runs.total == 0 {
        Text("No usage recorded for this folder.", bundle: .module)
          .font(.callout).foregroundStyle(.secondary)
      }
      SessionUsagePopoverContent(
        figures: SessionUsageFigures(
          figures: result.figures, isTrackingEnabled: isTrackingEnabled,
          // The global first run says nothing about this folder’s coverage.
          runsRecordedSince: nil,
          tokenUnavailability: result.figures.total.hasReportedTokens ? nil : .noTranscript,
          agentNames: agentNames, showsContext: false),
        pricesFetchedAt: pricesFetchedAt, addsPadding: false)
      Text(
        "Usage follows the sessions’ current project. Deleted sessions cannot be attributed to a folder.",
        bundle: .module
      )
      .font(.caption).foregroundStyle(.secondary)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// Like the session popover, its content supplies the height. A scroll view's unconstrained
/// fitting height is too small for NSPopover and can hide all but a sliver of the figures.
struct FolderUsagePopoverLayout<Content: View>: View {
  @ViewBuilder var content: () -> Content

  var body: some View {
    content()
      .padding(14)
      .frame(width: SessionUsagePopover.width, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      // The one-line section header must not truncate the popover it presents.
      .lineLimit(nil)
      .textCase(nil)
      // A section header supplies a muted foreground and an inactive control context. The
      // popover is its own surface: start with the same primary labels as a session's usage.
      .font(.body)
      .foregroundStyle(Color.primary)
      .environment(\.controlActiveState, .active)
  }
}
