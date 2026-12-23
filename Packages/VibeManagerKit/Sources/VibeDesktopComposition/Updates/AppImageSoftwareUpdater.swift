import Foundation
import VibeApplication

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Linux's updater (#515): reads the feed, asks in the window, downloads the AppImage, checks it
/// against the maintainer's key, puts it in the place of the one running, and has it opened once the
/// application has quit. A copy it cannot replace — the `tar.gz`, an AppImage in `/opt` — is told of
/// the version, with its page.
@MainActor
public final class AppImageSoftwareUpdater: RelaunchingUpdater {
  /// What the window does for it.
  public struct Hooks {
    public var ask: @MainActor (WindowQuestion) async -> Int
    /// The user is in the middle of something: a version found by itself waits in the menu.
    public var isBusy: @MainActor () -> Bool
    public var openURL: @MainActor (URL) -> Void
    /// What went wrong, for the diagnostics.
    public var failed: @MainActor (_ step: DiagnosticToken) -> Void

    public init(
      ask: @escaping @MainActor (WindowQuestion) async -> Int,
      isBusy: @escaping @MainActor () -> Bool = { false },
      openURL: @escaping @MainActor (URL) -> Void = { _ in },
      failed: @escaping @MainActor (DiagnosticToken) -> Void = { _ in }
    ) {
      self.ask = ask
      self.isBusy = isBusy
      self.openURL = openURL
      self.failed = failed
    }
  }

  private enum Key {
    static let lastCheck = "updates.lastCheck"
    static let skipped = "updates.skippedVersion"
  }

  /// Everything a check needs, there only when updates are.
  private struct Source {
    let feed: URL
    let key: UpdateKey
  }

  public let availability: UpdateAvailability
  public let reach: UpdateReach
  public var onChange: (() -> Void)?
  public var relaunchGate: ((UpdateCandidate, Bool) -> Void)?
  public private(set) var waitingVersion: String?
  public private(set) var download: UpdateDownloadProgress?

  private let package: UpdatePackage?
  private let source: Source?
  private let image: AppImageFile?
  private let defaults: UserDefaults
  private let store: UpdateSettingsStore
  private let hooks: Hooks
  private let now: () -> Date
  private let network: () -> URLSessionConfiguration
  private var isWorking = false
  /// Downloaded and checked, beside the AppImage.
  private var staged: (item: UpdateFeed.Item, file: URL)?
  /// Being downloaded, there in part.
  private var partial: URL?
  private let schedule: UpdateSchedule

  /// - Parameter image: the AppImage this copy was opened from, if any (`$APPIMAGE`).
  public init(
    package: UpdatePackage?, image: String?, environment: [String: String],
    defaults: UserDefaults, hooks: Hooks, now: @escaping () -> Date = { Date() },
    network: @escaping () -> URLSessionConfiguration = { .ephemeral }
  ) {
    self.network = network
    self.package = package
    self.defaults = defaults
    store = UpdateSettingsStore(defaults: defaults)
    self.hooks = hooks
    self.now = now
    schedule = UpdateSchedule(now: now)
    self.image = AppImageFile(path: image)
    reach = self.image == nil ? .notice : .full
    let key = package?.publicKey.flatMap(UpdateKey.init(base64:))
    if let key, let feed = package?.feed {
      source = Source(feed: feed, key: key)
    } else {
      source = nil
    }
    // No signature says that a build is the maintainer's outside the Mac (#514): its package does.
    availability = UpdateAvailability.evaluate(
      environment: environment, isSignedWithDeveloperID: package != nil,
      hasPublicKey: source != nil)
  }

  // MARK: - SoftwareUpdating

  public var settings: UpdateSettings {
    get { store.settings }
    set {
      store.settings = newValue
      discardUnwanted()
      onChange?()
    }
  }

  public var canCheck: Bool { availability == .available && !isWorking }
  public var lastCheck: Date? { defaults.object(forKey: Key.lastCheck) as? Date }
  public var readyToInstall: UpdateCandidate? {
    staged.map { UpdateCandidate(version: $0.item.version, hostProtocol: $0.item.hostProtocol) }
  }
  public var canOfferReadyUpdate: Bool { staged != nil && !isWorking }

  public func checkNow() {
    guard canCheck else { return }
    if staged != nil { return offerReadyUpdate() }
    Task { await check(askedByUser: true) }
  }

  public func offerReadyUpdate() {
    guard canOfferReadyUpdate, let ready = readyToInstall else { return }
    relaunchGate?(ready, true)
  }

  // MARK: - Looking

  /// Looks by itself from now on, as often as the settings say.
  public func start() {
    guard availability == .available else { return }
    image?.removeLeftovers()
    schedule.start { [weak self] in
      if let self, self.isDue { await self.check(askedByUser: false) }
    }
  }

  var isDue: Bool {
    canCheck && staged == nil && schedule.isDue(settings, lastCheck: lastCheck)
  }

  func check(askedByUser: Bool) async {
    guard canCheck, let source, let package else { return }
    isWorking = true
    schedule.tried()
    onChange?()
    let found: UpdateFeed.Item?
    do {
      let feed = try await UpdateDownload.feed(at: source.feed, configuration: network())
      found = feed.candidate(
        above: package.build, unstable: settings.channel == .unstable)
    } catch {
      isWorking = false
      onChange?()
      hooks.failed("check")
      if askedByUser { _ = await hooks.ask(UpdateWording.checkFailed) }
      return
    }
    looked()
    guard let found else {
      waitingVersion = nil
      onChange?()
      if askedByUser { _ = await hooks.ask(UpdateWording.upToDate(package.version)) }
      return
    }
    if askedByUser {
      defaults.removeObject(forKey: Key.skipped)
    } else if defaults.string(forKey: Key.skipped) == found.version {
      return
    }
    // Before a word is said of it: what is not the maintainer's is not a version of Polyvibe.
    guard found.isSigned(by: source.key) else {
      hooks.failed("signature")
      if askedByUser { _ = await hooks.ask(UpdateWording.refused) }
      return
    }
    if !askedByUser, reach == .full, settings.automaticallyDownloads {
      // Installed as the application quits: nothing is asked, the settings and the menu say it.
      return await stage(found, askedByUser: false)
    }
    waitingVersion = found.version
    onChange?()
    if !askedByUser, hooks.isBusy() { return }
    await offer(found, askedByUser: askedByUser, current: package.version)
  }

  private func looked() {
    isWorking = false
    defaults.set(now(), forKey: Key.lastCheck)
    onChange?()
  }

  private func offer(_ item: UpdateFeed.Item, askedByUser: Bool, current: String) async {
    let answer = await hooks.ask(
      UpdateWording.found(
        item, current: current, isInstalled: reach == .full, askedByUser: askedByUser))
    switch UpdateWording.Found(rawValue: answer) {
    case .install:
      guard reach == .full else {
        // Opens outside: the release's page on GitHub, made here from a version that is signed.
        if let page = item.page { hooks.openURL(page) }
        return
      }
      await stage(item, askedByUser: true)
      if let ready = readyToInstall { relaunchGate?(ready, false) }
    case .skip:
      defaults.set(item.version, forKey: Key.skipped)
      waitingVersion = nil
      onChange?()
    case .later, nil:
      break
    }
  }

  // MARK: - Downloading

  private func stage(_ item: UpdateFeed.Item, askedByUser: Bool) async {
    guard canCheck, let image else { return }
    isWorking = true
    download = UpdateDownloadProgress(version: item.version, fraction: 0)
    onChange?()
    let file = image.newStagingFile()
    partial = file
    let failure: (any Error)?
    do {
      try await UpdateDownload.archive(of: item, to: file, configuration: network()) { [weak self] fraction in
        Task { @MainActor in self?.progressed(to: fraction, of: item.version) }
      }
      failure = nil
    } catch {
      failure = error
    }
    isWorking = false
    download = nil
    partial = nil
    if let failure {
      onChange?()
      let isRefused = [.notTheSigned, .tooLarge].contains(failure as? UpdateFailure)
      hooks.failed(isRefused ? "archive" : "download")
      if askedByUser {
        _ = await hooks.ask(
          isRefused ? UpdateWording.refused : UpdateWording.downloadFailed(item.version))
      }
      return
    }
    staged = (item, file)
    waitingVersion = nil
    discardUnwanted()
    onChange?()
  }

  /// Back on the stable channel, a release candidate is neither installed nor said any more.
  private func discardUnwanted() {
    guard settings.channel == .stable else { return }
    if let staged, UpdateFeed.isCandidate(staged.item.version) { discard(staged.file) }
    if let waitingVersion, UpdateFeed.isCandidate(waitingVersion) { self.waitingVersion = nil }
  }

  private func discard(_ file: URL) {
    staged = nil
    try? FileManager.default.removeItem(at: file)
  }

  private func progressed(to fraction: Double, of version: String) {
    guard download?.version == version else { return }
    download = UpdateDownloadProgress(version: version, fraction: fraction)
    onChange?()
  }

  // MARK: - Installing

  public func prepareInstallation() async -> Bool {
    guard let staged else { return false }
    // Looked at before the application quits for it, while there is a window to say it in.
    if isInstallable(staged.item, from: staged.file) { return true }
    discard(staged.file)
    hooks.failed("install")
    onChange?()
    _ = await hooks.ask(UpdateWording.notInstalled(staged.item.version))
    return false
  }

  /// Read again from the disk: it may have waited there for days.
  private func isInstallable(_ item: UpdateFeed.Item, from file: URL) -> Bool {
    image?.isReplaceable == true && (try? UpdateDownload.matches(file, item)) == true
  }

  public func setReadyUpdateAside() { onChange?() }

  public func applicationWillExit(installing: Bool, relaunching: Bool) {
    if let partial { try? FileManager.default.removeItem(at: partial) }
    if let staged {
      do {
        guard installing, let image, isInstallable(staged.item, from: staged.file) else {
          throw UpdateFailure.notTheSigned
        }
        try image.replace(with: staged.file)
      } catch {
        // The version before is there still, whole.
        discard(staged.file)
        if installing { hooks.failed("install") }
      }
    }
    if relaunching { image?.openAfterExit() }
  }
}
