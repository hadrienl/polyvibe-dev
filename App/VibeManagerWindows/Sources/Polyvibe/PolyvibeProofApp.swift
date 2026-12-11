import SwiftCrossUI

#if os(Windows)
  import WinUIBackend
#elseif os(Linux)
  import GtkBackend
#endif

/// The proof window of #491: the shape of Polyvibe's main window, filled with made-up sessions and
/// messages, to judge SwiftCrossUI before the interface is ported on it. Every launch writes its
/// measures to `polyvibe-mesures.json` (see `ProofRun`). Launched with `--measure <file>` (or
/// `POLYVIBE_PROOF_MEASURE=<file>`), it drives itself, writes what it measured to that file, and
/// quits. Started by `PolyvibeEntry` when one of those, or `--proof`, asks for it.
struct PolyvibeProofApp: App {
  init() {
    ProofRun.shared.recordEntry()
    // Before WinUI starts, which needs it.
    ProofRun.shared.runtime = NativeHooks.ensureWindowsAppRuntime()
  }

  var body: some Scene {
    WindowGroup("Polyvibe") {
      ProofWindow()
    }
    .defaultSize(width: ProofLayout.defaultSize.width, height: ProofLayout.defaultSize.height)
  }
}
