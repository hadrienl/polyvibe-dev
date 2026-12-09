import AppKit
import Foundation
import VibeApplication
import VibeDomain
import VibePresentation

// What the models of VibePresentation are given on the Mac (#492): AppKit's answer to each port
// they take, as the initialisers the views, the composition and the tests have always called.

extension PermissionsModel {
  public convenience init(
    gate: FullDiskAccessGate,
    control: (any AgentRunnerControl)? = nil,
    restartHost: RestartAgentHost? = nil,
    now: @escaping @MainActor () -> Date = Date.init
  ) {
    self.init(
      gate: gate, control: control, restartHost: restartHost,
      // Opens outside: the constant address of System Settings' Full Disk Access.
      openURL: { NSWorkspace.shared.open($0) }, now: now)
  }
}

extension QuotaModel {
  public convenience init(
    service: AccountQuotaService = AccountQuotaService(), defaults: UserDefaults? = nil,
    watchInterval: Duration = .seconds(60), backgroundInterval: Duration = .seconds(600)
  ) {
    self.init(
      service: service, defaults: defaults, watchInterval: watchInterval,
      backgroundInterval: backgroundInterval, isApplicationActive: { NSApplication.shared.isActive }
    )
  }
}

extension UsageModel {
  public convenience init(
    service: UsageService, refreshInterval: Duration = .seconds(30),
    quotas: QuotaModel = QuotaModel(), defaults: UserDefaults? = nil
  ) {
    self.init(
      service: service, refreshInterval: refreshInterval, quotas: quotas, defaults: defaults,
      observingSleep: { SleepObserver(recorder: $0) })
  }
}

extension SessionAppearancePaletteModel {
  public convenience init(
    store: any SessionAppearancePaletteStore = InMemorySessionAppearancePaletteStore()
  ) {
    self.init(store: store, isDrawable: SymbolCatalog.isDrawable)
  }
}

/// Tells the recorder when the Mac sleeps and wakes: the time between is not running time.
private final class SleepObserver: @unchecked Sendable {
  private var tokens: [NSObjectProtocol] = []

  init(recorder: UsageRecorder) {
    let center = NSWorkspace.shared.notificationCenter
    tokens.append(
      center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) {
        _ in Task { await recorder.systemWillSleep() }
      })
    tokens.append(
      center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) {
        _ in Task { await recorder.systemDidWake() }
      })
  }

  deinit {
    for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
  }
}
