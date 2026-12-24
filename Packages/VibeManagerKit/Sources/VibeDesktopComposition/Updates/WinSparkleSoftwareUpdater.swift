import Foundation
import VibeApplication

/// What WinSparkle is given before it starts (#515).
public struct WinSparkleConfiguration: Equatable, Sendable {
  public var feed: URL
  public var publicKey: String
  public var version: String
  public var build: String
  /// Where it keeps what it remembers, under the user's own part of the registry.
  public var registryPath: String
  /// A language of its own names, `fr`, `pt-BR`; English for one it does not have, Hindi alone.
  public var language: String

  public init(
    feed: URL, publicKey: String, version: String, build: String, registryPath: String,
    language: String
  ) {
    self.feed = feed
    self.publicKey = publicKey
    self.version = version
    self.build = build
    self.registryPath = registryPath
    self.language = language
  }
}

/// What WinSparkle tells, from threads of its own.
public enum WinSparkleEvent: Equatable, Sendable {
  /// A check, or its window, came to its end.
  case ended
  /// It failed, and WinSparkle said so in its window.
  case failed
  /// The installer is downloaded, its signature is good, and the user asked to install it.
  /// `digest`: its SHA-256 at that moment, `nil` when it could not be read. WinSparkle does not give
  /// the signature: the digest is what tells, later, that the file is still the one it checked.
  case installer(path: String, digest: String?)

  /// Read at once, on the thread WinSparkle tells it from, before it lets go of the file.
  public static func installer(at path: String) -> WinSparkleEvent {
    .installer(
      path: path, digest: try? UpdateDownload.digest(of: URL(fileURLWithPath: path)).sum)
  }
}

/// What the installer says of itself in its version resource.
public struct WinSparkleInstaller: Equatable, Sendable {
  public var version: String
  public var build: UpdateBuild
  public var hostProtocol: Int?

  /// - Parameters:
  ///   - product: its product version, `1.2.0-rc.1`, which is Polyvibe.exe's.
  ///   - file: the text of its file version, `140.1+host.1`: the build, for which Windows' own four
  ///     numbers have no room, then the core of the terminal host's protocol, as
  ///     `Scripts/windows/installer.ps1` writes them.
  public init?(product: String, file: String) {
    let version = product.trimmingCharacters(in: .whitespaces)
    let parts = file.trimmingCharacters(in: .whitespaces).split(separator: "+", maxSplits: 1)
    guard !version.isEmpty, let build = parts.first.flatMap({ UpdateBuild(String($0)) })
    else { return nil }
    self.version = version
    self.build = build
    hostProtocol = parts.count > 1 && parts[1].hasPrefix("host.") ? Int(parts[1].dropFirst(5)) : nil
  }
}

/// WinSparkle's library, or a double in the tests.
@MainActor
public protocol WinSparkleEngine: AnyObject {
  /// `false` when the library is missing or refuses the key.
  func start(
    _ configuration: WinSparkleConfiguration, events: @escaping @Sendable (WinSparkleEvent) -> Void
  ) -> Bool
  func setFeed(_ feed: URL)
  var lastCheck: Date? { get }
  /// Looks now, in a window that says what it found.
  func check()
  /// Looks now, and shows something only if there is a version to offer.
  func checkQuietly()
  /// This program, and whether the installer put it there: the portable archive runs from a folder
  /// that the installer leaves as it is.
  var program: String { get }
  var isInstalled: Bool { get }
  func installer(at path: String) -> WinSparkleInstaller?
  /// Starts the installer, which goes on once this process has ended.
  func run(installer path: String, arguments: [String]) -> Bool
}

/// Windows' updater (#515): WinSparkle looks for versions, shows them, downloads them and checks
/// their signature, in its own windows; what comes before Polyvibe quits is Polyvibe's, and it starts
/// the installer itself, as the last thing it does.
@MainActor
public final class WinSparkleSoftwareUpdater: RelaunchingUpdater {
  public private(set) var availability: UpdateAvailability
  /// WinSparkle downloads nothing unasked.
  public let reach = UpdateReach.asked
  public var onChange: (() -> Void)?
  public var relaunchGate: ((UpdateCandidate, Bool) -> Void)?
  /// WinSparkle shows what it finds: nothing waits.
  public let waitingVersion: String? = nil

  /// The version whose installer Windows did not start, to be said at the next launch.
  private static let notStarted = "updates.installerNotStarted"
  /// The version whose installer was started: another one running at the next launch, it is said that
  /// it stopped. It is silent then, and may lack a component of Microsoft's (#514).
  private static let started = "updates.installerStarted"
  /// Whether the installer had changed when its turn came, to be said at the next launch.
  private static let changed = "updates.installerChanged"

  private let defaults: UserDefaults
  private let package: UpdatePackage?
  private let engine: any WinSparkleEngine
  private let store: UpdateSettingsStore
  private let registryPath: String
  private let language: String
  private let ask: @MainActor (WindowQuestion) async -> Int
  private let failed: @MainActor (DiagnosticToken) -> Void
  private let schedule = UpdateSchedule()
  private var ready: (candidate: UpdateCandidate, path: String, digest: String)?

  public init(
    package: UpdatePackage?, engine: any WinSparkleEngine, environment: [String: String],
    defaults: UserDefaults, registryPath: String, language: String,
    ask: @escaping @MainActor (WindowQuestion) async -> Int,
    failed: @escaping @MainActor (DiagnosticToken) -> Void = { _ in }
  ) {
    self.defaults = defaults
    self.package = package
    self.engine = engine
    store = UpdateSettingsStore(defaults: defaults)
    self.registryPath = registryPath
    self.language = language
    self.ask = ask
    self.failed = failed
    availability = UpdateAvailability.evaluate(
      environment: environment, isSignedWithDeveloperID: package != nil,
      hasPublicKey: package?.publicKey.flatMap(UpdateKey.init(base64:)) != nil
        && package?.feed != nil)
  }

  /// Starts WinSparkle, once the window is there. It then looks when Polyvibe tells it to: its own
  /// timer ends at the first check without a network, and does not read a setting changed.
  public func start() {
    guard availability == .available, let package, let key = package.publicKey, let feed
    else { return }
    let started = engine.start(
      WinSparkleConfiguration(
        feed: feed, publicKey: key, version: package.version, build: package.build.description,
        registryPath: registryPath, language: language)
    ) { [weak self] event in
      Task { @MainActor in self?.received(event) }
    }
    if let version = defaults.string(forKey: Self.notStarted) {
      defaults.removeObject(forKey: Self.notStarted)
      Task { _ = await ask(UpdateWording.installerNotStarted(version)) }
    }
    if let version = defaults.string(forKey: Self.started) {
      defaults.removeObject(forKey: Self.started)
      if version != package.version, engine.isInstalled {
        Task { _ = await ask(UpdateWording.installerStopped(version)) }
      }
    }
    if defaults.bool(forKey: Self.changed) {
      defaults.removeObject(forKey: Self.changed)
      Task { _ = await ask(UpdateWording.refused) }
    }
    if started {
      schedule.start { [weak self] in self?.checkIfDue() }
    } else {
      availability = .unavailable(.failed)
      failed("start")
    }
    onChange?()
  }

  func checkIfDue() {
    // One already downloaded waits for the application to quit: it is not offered again.
    guard canCheck, ready == nil, schedule.isDue(settings, lastCheck: lastCheck) else { return }
    schedule.tried()
    engine.checkQuietly()
  }

  /// The feed of the channel chosen.
  private var feed: URL? {
    store.settings.channel == .unstable ? package?.unstableFeed ?? package?.feed : package?.feed
  }

  public var settings: UpdateSettings {
    get { store.settings }
    set {
      store.settings = newValue
      if availability == .available, let feed { engine.setFeed(feed) }
      if newValue.channel == .stable, let ready, UpdateFeed.isCandidate(ready.candidate.version) {
        self.ready = nil
      }
      onChange?()
    }
  }

  public var canCheck: Bool { availability == .available }
  public var lastCheck: Date? { availability == .available ? engine.lastCheck : nil }
  public var readyToInstall: UpdateCandidate? { ready?.candidate }
  public var canOfferReadyUpdate: Bool { ready != nil }

  public func checkNow() {
    guard canCheck else { return }
    if ready != nil { return offerReadyUpdate() }
    schedule.tried()
    engine.check()
  }

  public func offerReadyUpdate() {
    guard let ready else { return }
    relaunchGate?(ready.candidate, true)
  }

  func received(_ event: WinSparkleEvent) {
    switch event {
    case .ended:
      onChange?()
    case .failed:
      failed("check")
      onChange?()
    case .installer(let path, let digest):
      // What its signature covers, unlike the feed: an older installer, offered again under a higher
      // number, says its own.
      guard let package, let digest, let installer = engine.installer(at: path),
        installer.build > package.build
      else {
        failed("installer")
        Task { _ = await ask(UpdateWording.refused) }
        return
      }
      // From the portable archive the next version runs from another folder, where the host knows no
      // one (ExecutablePeerVerifier): as good as one that speaks another protocol.
      let candidate = UpdateCandidate(
        version: installer.version,
        hostProtocol: engine.isInstalled ? installer.hostProtocol : Self.noProtocol)
      ready = (candidate, path, digest)
      onChange?()
      relaunchGate?(candidate, true)
    }
  }

  private static let noProtocol = 0

  public func prepareInstallation() async -> Bool {
    guard let ready else { return false }
    // Kept in the user's temporary folder, which anything may have emptied or written in since: it
    // may have waited there for days after Later.
    let file = URL(fileURLWithPath: ready.path)
    let digest = await Task.detached { try? UpdateDownload.digest(of: file).sum }.value
    if digest == ready.digest { return true }
    self.ready = nil
    failed("install")
    onChange?()
    _ = await ask(
      digest == nil
        ? UpdateWording.downloadFailed(ready.candidate.version) : UpdateWording.refused)
    return false
  }

  public func setReadyUpdateAside() { onChange?() }

  public func applicationWillExit(installing: Bool, relaunching: Bool) {
    guard installing, let ready else { return }
    // Again, as the last thing before it runs: quitting takes a while, and installs a version put
    // off without asking.
    let file = URL(fileURLWithPath: ready.path)
    guard (try? UpdateDownload.digest(of: file).sum) == ready.digest else {
      failed("install")
      defaults.set(true, forKey: Self.changed)
      defaults.synchronize()
      return
    }
    // Silent: the user has answered already. The installer waits for this process to end, and opens
    // Polyvibe again if asked, this program when it fails (installer.iss).
    let arguments = ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/LOG", "/UPDATE"]
    let isStarted = engine.run(
      installer: ready.path,
      arguments: arguments + (relaunching ? ["/RELAUNCH=\(engine.program)"] : []))
    if !isStarted { failed("install") }
    // One or the other, never what an earlier try left.
    defaults.set(isStarted ? ready.candidate.version : nil, forKey: Self.started)
    defaults.set(isStarted ? nil : ready.candidate.version, forKey: Self.notStarted)
    // The process ends at once: nothing else would write it.
    defaults.synchronize()
  }
}
