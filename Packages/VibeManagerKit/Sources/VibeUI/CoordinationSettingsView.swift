import SwiftUI
import VibeApplication

/// Settings › Coordination (#352): how many children of one coordinator may run at once, and
/// whether a coordinator at rest is compacted (#690), and whether every child may publish
/// artifacts (#725).
struct CoordinationSettingsView: View {
  @Bindable var coordination: CoordinationModel

  var body: some View {
    Form {
      Section {
        Stepper(
          value: $coordination.maximumRunningChildren,
          in: CoordinationLimits.runningChildren
        ) {
          Text(
            "Children running at once: \(coordination.maximumRunningChildren)", bundle: .module,
            comment: "Settings › Coordination: how many child sessions of a coordinator may run.")
          Text(
            "A coordinator starts no more agents than this at once. Each one takes the Mac’s memory and tokens.",
            bundle: .module)
        }
        .accessibilityIdentifier("settings-coordination-limit")
        Toggle(isOn: $coordination.compactsCoordinators) {
          Text(
            "Compact a coordinator at rest", bundle: .module,
            comment: "Settings › Coordination: the application compacts a coordinator’s context.")
          Text(
            "Polyvibe asks a coordinator to compact its conversation when its context has grown, before it is told about its children, so that each event costs fewer tokens. Needs usage tracking and Claude Code.",
            bundle: .module)
        }
        .accessibilityIdentifier("settings-coordination-compaction")
        Toggle(isOn: $coordination.childrenPublishArtifacts) {
          Text(
            "Let every child publish artifacts", bundle: .module,
            comment: "Settings › Coordination: children are started with the Artifact tool.")
          Text(
            "Off, a child can publish an artifact only when its coordinator asks for it: the tool takes a quarter of what an agent reads at each call. Claude Code only.",
            bundle: .module)
        }
        .accessibilityIdentifier("settings-coordination-artifacts")
      } header: {
        Text(
          "Coordinator Sessions", bundle: .module, comment: "A section of Settings › Coordination.")
      } footer: {
        Text(
          """
          A coordinator session creates and follows child sessions, one per task. It never answers \
          a child’s permission or question for you: they wait for you in the palette.
          """,
          bundle: .module
        )
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .formStyle(.grouped)
  }
}
