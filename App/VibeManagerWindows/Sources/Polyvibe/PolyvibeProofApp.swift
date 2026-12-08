import SwiftCrossUI

#if os(Windows)
  import WinUIBackend
#elseif os(Linux)
  import GtkBackend
#endif

/// The proof window of #491: the shape of Polyvibe's main window, filled with made-up sessions and
/// messages, to judge SwiftCrossUI before the interface is ported on it. Launched with
/// `--measure <file>` (or `POLYVIBE_PROOF_MEASURE=<file>`), it measures itself, writes what it
/// measured to that file, and quits.
@main
struct PolyvibeProofApp: App {
  init() {
    ProofRun.shared.recordEntry()
  }

  var body: some Scene {
    WindowGroup("Polyvibe") {
      ProofWindow()
    }
    .defaultSize(width: ProofLayout.windowWidth, height: ProofLayout.windowHeight)
  }
}
