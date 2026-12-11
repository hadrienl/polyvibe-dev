import Foundation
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
    #if os(Windows)
      // Before WinUI starts its apartment (#756).
      WinUIApartment.choose()
    #endif
    // Before WinUI starts, which needs it.
    ProofRun.shared.runtime = NativeHooks.ensureWindowsAppRuntime()
  }

  static let minimal = ProcessInfo.processInfo.environment["POLYVIBE_PROOF_MINIMAL"] == "1"

  var body: some Scene {
    WindowGroup("Polyvibe") {
      if Self.minimal {
        // A window of a text and a button only, for UI Automation's probe (#756).
        VStack {
          Text("Polyvibe")
          Button("OK") {}
        }
        .padding(20)
      } else {
        ProofWindow()
      }
    }
    .defaultSize(width: ProofLayout.defaultSize.width, height: ProofLayout.defaultSize.height)
  }
}
