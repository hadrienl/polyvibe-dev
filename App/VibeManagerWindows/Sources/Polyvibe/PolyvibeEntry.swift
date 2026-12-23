import Foundation
import SwiftCrossUI

#if os(Linux) || os(Windows)
  import VibeApplication
  import VibeDesktopComposition
  import VibePersistence
  import VibeTerminal
#endif

/// The one executable is several programs, as on the Mac (`App/VibeManagerApp`): given
/// `--terminal-host` it is the terminal host (ADR 0017, #502); on Linux, given `--terminal-exec`, a
/// side terminal's shell taking its terminal (#43); started by an agent, its activity hook or the
/// bridge to its tools (#505). Those never return and open no window.
/// Otherwise it is Polyvibe (#493), or the proof window of #491 when `--proof`, `--measure` or a
/// `POLYVIBE_PROOF_` variable asks for it, as the interface proof's runs do.
@main
enum PolyvibeEntry {
  static func main() {
    #if os(Linux)
      // First: the shell it becomes should inherit as little of this process as possible.
      ControllingTerminal.runIfRequested()
    #endif
    #if os(Linux) || os(Windows)
      AgentHelpers.runIfRequested()
      TerminalHost.runIfRequested(diagnostics: { directory in
        Diagnostics.standard(location: DiagnosticsLocation(directory: directory), origin: .host).0
      })
    #endif
    if isProofRequested(
      arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
    {
      chooseApartment()
      PolyvibeProofApp.main()
      return
    }
    #if os(Linux)
      // The application and the terminal host start side terminals through this very executable.
      ControllingTerminal.useTrampoline(at: Bundle.main.executablePath)
    #endif
    // Before anything is composed: a second launch on the same data leaves here (#436).
    SingleInstance.claim()
    chooseApartment()
    PolyvibeApp.main()
  }

  /// WinUI's COM apartment (#756), chosen before WinUI starts. For the application, after
  /// `SingleInstance.claim()`: the launch that goes on is the only one on its data, and the
  /// process's name is then its data folder's identifier, the key both WinUIBackend's redirection
  /// and `WinUIApartment`'s mutex take — one instance per data folder, as on the Mac.
  private static func chooseApartment() {
    #if os(Windows)
      WinUIApartment.choose()
    #endif
  }

  static func isProofRequested(arguments: [String], environment: [String: String]) -> Bool {
    arguments.contains("--proof") || arguments.contains("--measure")
      || environment.keys.contains { $0.hasPrefix("POLYVIBE_PROOF_") }
  }
}
