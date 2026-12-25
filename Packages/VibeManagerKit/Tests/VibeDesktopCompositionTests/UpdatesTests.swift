import Foundation
import Testing
import VibeApplication
import VibePresentation

@testable import VibeDesktopComposition

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The updates of Windows and Linux (#515), with a key made for each test.
@MainActor
@Suite("Updates outside the Mac", .serialized, .timeLimit(.minutes(1)))
struct UpdatesTests {
  /// Answers `http://localhost/<name>` with the bytes set for it.
  final class Server: URLProtocol {
    nonisolated(unsafe) static var files: [String: Data] = [:]

    override class func canInit(with request: URLRequest) -> Bool {
      request.url?.host == "localhost"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      let name = request.url?.lastPathComponent ?? ""
      let body = Self.files[name]
      guard let url = request.url,
        let response = HTTPURLResponse(
          url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
          headerFields: [:])
      else { return }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      if let body { client?.urlProtocol(self, didLoad: body) }
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func network() -> URLSessionConfiguration {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [Server.self]
      return configuration
    }
  }

  private static let archive = Data((0..<200_000).map { UInt8($0 % 251) })

  private static func item(
    _ version: String, build: String, channel: String? = nil, hostProtocol: Int = 1,
    archive: Data = Self.archive, signedBy key: Curve25519.Signing.PrivateKey
  ) throws -> UpdateFeed.Item {
    var item = UpdateFeed.Item(
      version: version, build: build, channel: channel, hostProtocol: hostProtocol,
      archive: try #require(URL(string: "http://localhost/Polyvibe.AppImage")),
      length: Int64(archive.count),
      sha256: SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined(),
      edSignature: "", notes: nil)
    item.edSignature = try key.signature(for: item.statement).base64EncodedString()
    return item
  }

  private static func feed(_ items: [UpdateFeed.Item]) throws -> Data {
    let entries = items.map { item in
      var entry: [String: Any] = [
        "version": item.version, "build": item.build, "hostProtocol": item.hostProtocol,
        "archive": item.archive.absoluteString, "length": item.length, "sha256": item.sha256,
        "edSignature": item.edSignature,
      ]
      entry["channel"] = item.channel
      return entry
    }
    return try JSONSerialization.data(withJSONObject: ["items": entries])
  }

  /// An AppImage in a folder of its own, its updater, and what it asked.
  @MainActor
  private final class Copy {
    let folder: URL
    let image: URL
    let suite = "polyvibe-updates-tests-" + UUID().uuidString
    let key = Curve25519.Signing.PrivateKey()
    var asked: [WindowQuestion] = []
    var answers: [Int] = []
    var opened: [URL] = []
    var failures: [DiagnosticToken] = []
    var isBusy = false
    var offered: [UpdateCandidate] = []
    var confirmed: [Bool] = []
    var now = Date()

    init() throws {
      folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("VibeUpdates-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      image = folder.appendingPathComponent("My Polyvibe.AppImage")
      try Data("before".utf8).write(to: image)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: image.path)
    }

    func updater(
      build: String = "10", environment: [String: String] = [:], isAppImage: Bool = true
    ) throws -> AppImageSoftwareUpdater {
      let updater = AppImageSoftwareUpdater(
        package: UpdatePackage(
          version: "1.0.0", build: try #require(UpdateBuild(build)),
          publicKey: key.publicKey.rawRepresentation.base64EncodedString(),
          feed: URL(string: "http://localhost/feed.json")),
        image: isAppImage ? image.path : nil, environment: environment,
        defaults: try #require(UserDefaults(suiteName: suite)),
        hooks: AppImageSoftwareUpdater.Hooks(
          ask: { [unowned self] question in
            asked.append(question)
            return answers.isEmpty ? question.cancelAnswer : answers.removeFirst()
          },
          isBusy: { [unowned self] in isBusy }, openURL: { [unowned self] in opened.append($0) },
          failed: { [unowned self] in failures.append($0) }),
        now: { [unowned self] in now }, network: { Server.network() })
      updater.relaunchGate = { [unowned self] in
        offered.append($0)
        confirmed.append($1)
      }
      return updater
    }

    var files: [String] {
      ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func remove() {
      try? FileManager.default.removeItem(at: folder)
      UserDefaults.standard.removePersistentDomain(forName: suite)
      Server.files = [:]
    }
  }

  // MARK: - The feed

  @Test("Builds are compared number by number")
  func builds() throws {
    let ordered = try ["9", "140", "140.1", "141"].map { try #require(UpdateBuild($0)) }
    #expect(ordered == ordered.shuffled().sorted())
    #expect(UpdateBuild("140") == UpdateBuild("140.0"))
    for wrong in ["", "1.", "1.a", "-1", "1 "] { #expect(UpdateBuild(wrong) == nil) }
  }

  @Test("The highest version of the channel is offered, never an older one")
  func channels() throws {
    let key = Curve25519.Signing.PrivateKey()
    let feed = UpdateFeed(items: [
      try Self.item("1.1.0", build: "11.1", signedBy: key),
      try Self.item("1.2.0-rc.1", build: "12", channel: "unstable", signedBy: key),
      try Self.item("1.0.0", build: "10", signedBy: key),
      try Self.item("9.0.0", build: "99", channel: "beta", signedBy: key),
      // Said to be final by a feed that is not signed.
      try Self.item("1.1.1-rc.1", build: "11.2", signedBy: key),
    ])
    let ten = try #require(UpdateBuild("10"))
    #expect(feed.candidate(above: ten, unstable: false)?.version == "1.1.0")
    #expect(feed.candidate(above: ten, unstable: true)?.version == "1.2.0-rc.1")
    let twelve = try #require(UpdateBuild("12"))
    #expect(feed.candidate(above: twelve, unstable: true) == nil)
  }

  @Test("Nothing said of a version can be changed without its signature")
  func statement() throws {
    let key = Curve25519.Signing.PrivateKey()
    let item = try Self.item("1.1.0", build: "11", signedBy: key)
    let trusted = try #require(
      UpdateKey(base64: key.publicKey.rawRepresentation.base64EncodedString()))
    #expect(item.isSigned(by: trusted))
    let changes: [(inout UpdateFeed.Item) -> Void] = [
      { $0.version = "1.2.0" }, { $0.build = "12" }, { $0.hostProtocol = 2 },
      { $0.length += 1 }, { $0.sha256 = String($0.sha256.reversed()) },
      { $0.edSignature = "" },
    ]
    for change in changes {
      var changed = item
      change(&changed)
      #expect(!changed.isSigned(by: trusted))
    }
    let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
    let stranger = try #require(UpdateKey(base64: other))
    #expect(!item.isSigned(by: stranger))
    #expect(UpdateKey(base64: "") == nil)
  }

  @Test("Only TLS, or this very machine")
  func addresses() {
    #expect(UpdatePackage.address("https://polyvibe.dev/appcast-linux.json") != nil)
    #expect(UpdatePackage.address("http://127.0.0.1:8000/feed.json") != nil)
    #expect(UpdatePackage.address("http://polyvibe.dev/appcast-linux.json") == nil)
    #expect(UpdatePackage.address("file:///tmp/feed.json") == nil)
  }

  // MARK: - The AppImage

  #if !os(Windows)
    @Test("A version is downloaded, checked, and takes the AppImage's place at once")
    func replaced() async throws {
      let copy = try Copy()
      defer { copy.remove() }
      let item = try Self.item("1.1.0", build: "11", signedBy: copy.key)
      Server.files = ["feed.json": try Self.feed([item]), "Polyvibe.AppImage": Self.archive]
      let updater = try copy.updater()
      #expect(updater.reach == .full)
      copy.answers = [0]
      await updater.check(askedByUser: true)
      #expect(copy.asked.count == 1)
      #expect(copy.offered == [UpdateCandidate(version: "1.1.0", hostProtocol: 1)])
      #expect(try Data(contentsOf: copy.image) == Data("before".utf8), "Not before the answer.")
      // The host left behind reads the file it opened, whatever takes its name.
      let running = try FileHandle(forReadingFrom: copy.image)
      defer { try? running.close() }
      #expect(copy.confirmed == [false], "The download may end long after the answer.")
      #expect(await updater.prepareInstallation())
      #expect(try Data(contentsOf: copy.image) == Data("before".utf8), "The quit can be cancelled.")
      #expect(updater.readyToInstall?.version == "1.1.0")
      updater.applicationWillExit(installing: true, relaunching: false)
      #expect(try Data(contentsOf: copy.image) == Self.archive)
      #expect(try running.readToEnd() == Data("before".utf8))
      #expect(FileManager.default.isExecutableFile(atPath: copy.image.path))
      #expect(copy.files == ["My Polyvibe.AppImage"])
    }

    @Test("An AppImage put there meanwhile, or a version the quit did not know of, changes nothing")
    func replacedByTheUser() async throws {
      for isTheirs in [true, false] {
        let copy = try Copy()
        defer { copy.remove() }
        let item = try Self.item("1.1.0", build: "11", signedBy: copy.key)
        Server.files = ["feed.json": try Self.feed([item]), "Polyvibe.AppImage": Self.archive]
        let updater = try copy.updater()
        copy.answers = [0]
        await updater.check(askedByUser: true)
        if isTheirs {
          let other = copy.folder.appendingPathComponent("other")
          try Data("theirs".utf8).write(to: other)
          try #require(rename(other.path, copy.image.path) == 0)
        }
        updater.applicationWillExit(installing: isTheirs, relaunching: false)
        let left = try Data(contentsOf: copy.image)
        #expect(left == Data((isTheirs ? "theirs" : "before").utf8))
        #expect(copy.files == ["My Polyvibe.AppImage"])
      }
    }

    @Test("Back on the stable channel, a candidate already downloaded is let go")
    func backToStable() async throws {
      let copy = try Copy()
      defer { copy.remove() }
      let item = try Self.item(
        "1.1.0-rc.1", build: "11", channel: "unstable", signedBy: copy.key)
      Server.files = ["feed.json": try Self.feed([item]), "Polyvibe.AppImage": Self.archive]
      let updater = try copy.updater()
      updater.settings.channel = .unstable
      copy.answers = [0]
      await updater.check(askedByUser: true)
      #expect(updater.readyToInstall?.version == "1.1.0-rc.1")
      updater.settings.channel = .stable
      #expect(updater.readyToInstall == nil)
      #expect(copy.files == ["My Polyvibe.AppImage"])
    }

    @Test("A check without an answer is not one: it is tried again an hour later")
    func withoutNetwork() async throws {
      let copy = try Copy()
      defer { copy.remove() }
      let updater = try copy.updater()
      await updater.check(askedByUser: false)
      #expect(copy.failures == ["check"])
      #expect(updater.lastCheck == nil)
      #expect(!updater.isDue)
      copy.now += 3_600
      #expect(updater.isDue)
    }

    @Test("Another application's AppImage, inherited from its terminal, is not this one")
    func inherited() {
      let theirs = ["APPIMAGE": "/apps/Editor.AppImage", "APPDIR": "/tmp/.mount_Editor"]
      #expect(AppImageFile.own(in: theirs, executable: "/home/me/polyvibe/Polyvibe") == nil)
      #expect(AppImageFile.own(in: theirs, executable: "/tmp/.mount_Editor2/Polyvibe") == nil)
      #expect(
        AppImageFile.own(in: theirs, executable: "/tmp/.mount_Editor/usr/bin/Polyvibe")
          == "/apps/Editor.AppImage")
      #expect(AppImageFile.own(in: [:], executable: "/usr/bin/Polyvibe") == nil)
    }

    @Test("An archive or a version that is not the maintainer's is refused, and nothing changes")
    func refused() async throws {
      let copy = try Copy()
      defer { copy.remove() }
      let item = try Self.item("1.1.0", build: "11", signedBy: copy.key)
      let stranger = try Self.item("1.1.0", build: "11", signedBy: Curve25519.Signing.PrivateKey())
      var damaged = Self.archive
      damaged[100_000] ^= 1
      let cases: [(UpdateFeed.Item, Data, DiagnosticToken, Int)] = [
        (stranger, Self.archive, "signature", 1), (item, damaged, "archive", 2),
        (item, Self.archive.dropLast(), "archive", 2), (item, Self.archive + [0], "archive", 2),
      ]
      for (offered, body, step, questions) in cases {
        Server.files = ["feed.json": try Self.feed([offered]), "Polyvibe.AppImage": Data(body)]
        let updater = try copy.updater()
        copy.asked = []
        copy.failures = []
        copy.answers = [0]
        await updater.check(askedByUser: true)
        #expect(copy.failures == [step])
        #expect(copy.asked.count == questions)
        #expect(copy.asked.last?.id == "update-refused")
        #expect(updater.readyToInstall == nil)
        #expect(copy.offered.isEmpty)
        #expect(copy.files == ["My Polyvibe.AppImage"])
        #expect(try Data(contentsOf: copy.image) == Data("before".utf8))
      }
    }

    @Test("What is changed on the disk after its download is not installed")
    func changedMeanwhile() async throws {
      let copy = try Copy()
      defer { copy.remove() }
      let item = try Self.item("1.1.0", build: "11", signedBy: copy.key)
      Server.files = ["feed.json": try Self.feed([item]), "Polyvibe.AppImage": Self.archive]
      let updater = try copy.updater()
      copy.answers = [0]
      await updater.check(askedByUser: true)
      let staged = try #require(copy.files.first { $0.hasPrefix(".polyvibe-update-") })
      try Data("other".utf8).write(to: copy.folder.appendingPathComponent(staged))
      #expect(await updater.prepareInstallation() == false)
      #expect(copy.asked.last?.id == "update-install")
      #expect(try Data(contentsOf: copy.image) == Data("before".utf8))
      #expect(copy.files == ["My Polyvibe.AppImage"])
    }

    @Test("Put off, a version is installed as the application quits")
    func atQuit() async throws {
      let copy = try Copy()
      defer { copy.remove() }
      let item = try Self.item("1.1.0", build: "11", signedBy: copy.key)
      Server.files = ["feed.json": try Self.feed([item]), "Polyvibe.AppImage": Self.archive]
      let updater = try copy.updater()
      updater.settings.automaticallyDownloads = true
      await updater.check(askedByUser: false)
      #expect(copy.asked.isEmpty, "Downloaded by itself: nothing is asked.")
      #expect(updater.readyToInstall?.version == "1.1.0")
      #expect(!updater.isDue)
      updater.applicationWillExit(installing: true, relaunching: false)
      #expect(try Data(contentsOf: copy.image) == Self.archive)
    }

    @Test("Found by itself while the user is busy, a version waits; skipped, it is not said again")
    func waiting() async throws {
      let copy = try Copy()
      defer { copy.remove() }
      let item = try Self.item("1.1.0", build: "11", signedBy: copy.key)
      Server.files = ["feed.json": try Self.feed([item])]
      let updater = try copy.updater()
      #expect(updater.isDue)
      copy.isBusy = true
      await updater.check(askedByUser: false)
      #expect(copy.asked.isEmpty)
      #expect(updater.waitingVersion == "1.1.0")
      #expect(!updater.isDue, "Once a day.")
      copy.isBusy = false
      copy.answers = [1]
      await updater.check(askedByUser: false)
      #expect(copy.asked.first?.defaultAnswer == 2, "Return, typed elsewhere, installs nothing.")
      #expect(updater.waitingVersion == nil)
      await updater.check(askedByUser: false)
      #expect(copy.asked.count == 1)
      await updater.check(askedByUser: true)
      #expect(copy.asked.count == 2, "Asked for, it is said again.")
    }

    @Test("A copy that cannot be replaced is told, with the release's page")
    func notice() async throws {
      let copy = try Copy()
      defer { copy.remove() }
      let item = try Self.item("1.1.0", build: "11", signedBy: copy.key)
      Server.files = ["feed.json": try Self.feed([item])]
      let archive = try copy.updater(isAppImage: false)
      #expect(archive.reach == .notice)
      copy.answers = [0]
      await archive.check(askedByUser: true)
      #expect(
        copy.opened.map(\.absoluteString)
          == ["https://github.com/hadrienl/polyvibe-dev/releases/tag/v1.1.0"])
      #expect(copy.offered.isEmpty)
      let ids = UpdatesForm.sections(of: UpdatesModel(updater: archive)).flatMap(\.rows).map(\.id)
      #expect(!ids.contains("update-downloads"))
    }
  #endif

  @Test("Without a key, or on data of its own, a copy looks for nothing and says why")
  func unavailable() throws {
    let copy = try Copy()
    defer { copy.remove() }
    let isolated = try copy.updater(environment: ["VIBE_DATA_DIRECTORY": "/tmp/elsewhere"])
    #expect(isolated.availability == .unavailable(.isolatedCopy))
    #expect(!isolated.canCheck)
    let defaults = try #require(UserDefaults(suiteName: copy.suite))
    let hooks = AppImageSoftwareUpdater.Hooks(ask: { $0.cancelAnswer })
    let keyless = AppImageSoftwareUpdater(
      package: UpdatePackage(version: "1.0.0", build: try #require(UpdateBuild("1"))), image: nil,
      environment: [:], defaults: defaults, hooks: hooks)
    #expect(keyless.availability == .unavailable(.notConfigured))
    let source = AppImageSoftwareUpdater(
      package: nil, image: nil, environment: [:], defaults: defaults, hooks: hooks)
    #expect(source.availability == .unavailable(.developmentBuild))
    let sections = UpdatesForm.sections(of: UpdatesModel(updater: source))
    #expect(sections.first?.id == "unavailable")
    #expect(
      sections.dropFirst().flatMap(\.rows).filter { $0.id != "update-state" }
        .allSatisfy { !$0.isEnabled })
  }

  // MARK: - WinSparkle

  @MainActor
  private final class Engine: WinSparkleEngine {
    var configuration: WinSparkleConfiguration?
    var feeds: [URL] = []
    var installer: WinSparkleInstaller?
    var runs: [[String]] = []
    var isStarted = true
    let lastCheck: Date? = nil
    func start(
      _ configuration: WinSparkleConfiguration,
      events: @escaping @Sendable (WinSparkleEvent) -> Void
    ) -> Bool {
      self.configuration = configuration
      return true
    }
    func setFeed(_ feed: URL) { feeds.append(feed) }
    var quietChecks = 0
    var isInstalled = true
    let program = "C:\\My tools\\Polyvibe.exe"
    func check() {}
    func checkQuietly() { quietChecks += 1 }
    func installer(at path: String) -> WinSparkleInstaller? { installer }
    func run(installer path: String, arguments: [String]) -> Bool {
      runs.append(arguments)
      return isStarted
    }
  }

  @Test("WinSparkle's installer is run as the application ends, unless it is an older one")
  func winSparkle() async throws {
    let copy = try Copy()
    defer { copy.remove() }
    let engine = Engine()
    var asked: [String] = []
    let updater = WinSparkleSoftwareUpdater(
      package: UpdatePackage(
        version: "1.0.0", build: try #require(UpdateBuild("10")),
        publicKey: copy.key.publicKey.rawRepresentation.base64EncodedString(),
        feed: URL(string: "https://polyvibe.dev/a.xml"),
        unstableFeed: URL(string: "https://polyvibe.dev/b.xml")),
      engine: engine, environment: [:],
      defaults: try #require(UserDefaults(suiteName: copy.suite)), registryPath: "Software\\Test",
      language: "fr",
      ask: {
        asked.append($0.id)
        return $0.cancelAnswer
      })
    updater.start()
    #expect(engine.configuration?.feed.lastPathComponent == "a.xml")
    updater.settings.automaticallyChecks = false
    updater.checkIfDue()
    #expect(engine.quietChecks == 0)
    updater.settings.automaticallyChecks = true
    updater.checkIfDue()
    updater.checkIfDue()
    #expect(engine.quietChecks == 1, "Turned on, it looks; once.")
    updater.settings.channel = .unstable
    #expect(engine.feeds.last?.lastPathComponent == "b.xml")

    var offered: [UpdateCandidate] = []
    updater.relaunchGate = { candidate, _ in offered.append(candidate) }
    engine.installer = WinSparkleInstaller(product: "0.9.0", file: "9+host.1")
    updater.received(.installer(at: copy.image.path))
    while asked.isEmpty { await Task.yield() }
    #expect(asked == ["update-refused"])
    #expect(offered.isEmpty)

    engine.installer = WinSparkleInstaller(product: "1.1.0", file: "10.1+host.2")
    updater.received(.installer(at: copy.image.path))
    #expect(offered == [UpdateCandidate(version: "1.1.0", hostProtocol: 2)])
    #expect(await updater.prepareInstallation())
    updater.applicationWillExit(installing: false, relaunching: true)
    #expect(engine.runs.isEmpty)
    updater.applicationWillExit(installing: true, relaunching: true)
    #expect(engine.runs.count == 1)
    #expect(engine.runs.first?.last == "/RELAUNCH=C:\\My tools\\Polyvibe.exe")

    // Refused by Windows, it is said at the next launch, once.
    engine.isStarted = false
    updater.applicationWillExit(installing: true, relaunching: true)
    asked = []
    updater.start()
    while asked.isEmpty { await Task.yield() }
    updater.start()
    for _ in 0..<20 { await Task.yield() }
    #expect(asked == ["update-installer"])

    // Started, but this version is still the one that opens: said at the next launch, once (#514).
    engine.isStarted = true
    updater.applicationWillExit(installing: true, relaunching: true)
    asked = []
    updater.start()
    while asked.isEmpty { await Task.yield() }
    updater.start()
    for _ in 0..<20 { await Task.yield() }
    #expect(asked == ["update-stopped"])

    // From the portable archive, the next version could not reach the host.
    engine.isInstalled = false
    engine.installer = WinSparkleInstaller(product: "1.1.0", file: "10.1+host.1")
    updater.received(.installer(at: copy.image.path))
    #expect(offered.last?.hostProtocol == 0)
  }

  @Test("An installer replaced since WinSparkle checked it is refused, and never started")
  func replacedInstaller() async throws {
    let copy = try Copy()
    defer { copy.remove() }
    let engine = Engine()
    engine.installer = WinSparkleInstaller(product: "1.1.0", file: "11+host.1")
    var asked: [String] = []
    let updater = WinSparkleSoftwareUpdater(
      package: UpdatePackage(
        version: "1.0.0", build: try #require(UpdateBuild("10")),
        publicKey: copy.key.publicKey.rawRepresentation.base64EncodedString(),
        feed: URL(string: "https://polyvibe.dev/a.xml")),
      engine: engine, environment: [:],
      defaults: try #require(UserDefaults(suiteName: copy.suite)), registryPath: "Software\\Test",
      language: "fr",
      ask: {
        asked.append($0.id)
        return $0.cancelAnswer
      })
    updater.start()
    let checked = Data("the installer WinSparkle checked".utf8)
    let other = Data("another one of the same length...".utf8.prefix(checked.count))
    #expect(other.count == checked.count)

    // Put off, replaced meanwhile, then accepted: refused while there is a window to say it in.
    try checked.write(to: copy.image)
    updater.received(.installer(at: copy.image.path))
    updater.setReadyUpdateAside()
    try other.write(to: copy.image)
    #expect(await updater.prepareInstallation() == false)
    #expect(asked == ["update-refused"])
    #expect(updater.readyToInstall == nil)

    // Replaced between that look and the end of the process: said at the next launch, once.
    try checked.write(to: copy.image)
    updater.received(.installer(at: copy.image.path))
    #expect(await updater.prepareInstallation())
    try other.write(to: copy.image)
    updater.applicationWillExit(installing: true, relaunching: true)
    #expect(engine.runs.isEmpty)
    asked = []
    updater.start()
    while asked.isEmpty { await Task.yield() }
    updater.start()
    for _ in 0..<20 { await Task.yield() }
    #expect(asked == ["update-refused"])

    // Gone altogether: downloaded again.
    updater.received(.installer(at: copy.image.path))
    try FileManager.default.removeItem(at: copy.image)
    asked = []
    #expect(await updater.prepareInstallation() == false)
    #expect(asked == ["update-download"])
    updater.received(.installer(at: copy.image.path))
    #expect(updater.readyToInstall == nil, "What cannot be read is not installed.")
  }

  @Test("An installer says its version, its build and its host's protocol")
  func installerVersion() {
    let whole = WinSparkleInstaller(product: "1.2.0-rc.1 ", file: "140.1+host.3 ")
    #expect(whole?.version == "1.2.0-rc.1")
    #expect(whole?.hostProtocol == 3)
    #expect(whole?.build == UpdateBuild("140.1"))
    #expect(WinSparkleInstaller(product: "1.2.0", file: "140")?.hostProtocol == nil)
    #expect(WinSparkleInstaller(product: "1.2.0", file: "") == nil)
  }

  // MARK: - Before the relaunch

  @MainActor
  private final class Updater: RelaunchingUpdater {
    var relaunchGate: ((UpdateCandidate, Bool) -> Void)?
    var onChange: (() -> Void)?
    let availability = UpdateAvailability.available
    var settings = UpdateSettings()
    let canCheck = true
    let lastCheck: Date? = nil
    let waitingVersion: String? = nil
    var readyToInstall: UpdateCandidate?
    var canOfferReadyUpdate: Bool { readyToInstall != nil }
    var isPrepared = true
    var asides = 0
    var exits: [[Bool]] = []
    init(_ hostProtocol: Int?) {
      readyToInstall = UpdateCandidate(version: "2.0.0", hostProtocol: hostProtocol)
    }
    func checkNow() {}
    func offerReadyUpdate() {}
    func prepareInstallation() async -> Bool { isPrepared }
    func setReadyUpdateAside() { asides += 1 }
    func applicationWillExit(installing: Bool, relaunching: Bool) {
      exits.append([installing, relaunching])
    }
  }

  @Test("Running agents are signalled before an update, and the answer stands for the one quit")
  func relaunch() async throws {
    // The core the version speaks, the answer given; what is asked, and what becomes of the agents.
    let cases: [(Int?, Int, String, Bool?)] = [
      (1, 0, "update-relaunch", true), (1, 1, "update-relaunch", false),
      (1, 2, "update-relaunch", nil), (2, 0, "update-stop", false), (2, 1, "update-stop", nil),
    ]
    for (speaks, answer, question, keeps) in cases {
      let updater = Updater(speaks)
      var asked: [WindowQuestion] = []
      var quits = 0
      var looks = 0
      let relauncher = UpdateRelauncher(
        updater: updater,
        surroundings: UpdateRelauncher.Surroundings(
          situation: { candidate in
            looks += 1
            return UpdateRelaunchSituation(
              hostedRunningCount: 2, inProcessRunningCount: 0, quitBehavior: .ask,
              isRestoring: looks == 1, isPresentingModal: false, currentHostProtocol: 1,
              candidate: candidate)
          },
          ask: {
            asked.append($0)
            return answer
          },
          quit: { quits += 1 }, pause: .milliseconds(1)))
      let ready = try #require(updater.readyToInstall)
      await relauncher.relaunch(for: ready)
      #expect(looks == 2, "Asked once the sessions are back.")
      #expect(asked.map(\.id) == [question])
      #expect(quits == (keeps == nil ? 0 : 1))
      #expect(updater.asides == (keeps == nil ? 1 : 0))
      #expect(relauncher.takeDecision() == keeps)
      #expect(relauncher.takeDecision() == nil)
      #expect(relauncher.quitBegins() == ready)
      relauncher.applicationWillExit()
      #expect(updater.exits == [[true, keeps != nil]])
      relauncher.quitCancelled()
      relauncher.applicationWillExit()
      #expect(updater.exits.last == [false, false])
    }
  }

  @Test("Without agents, a download that ends asks before the window closes")
  func confirmed() async throws {
    let updater = Updater(1)
    var quits = 0
    var answer = 1
    var asked: [String] = []
    let relauncher = Self.relauncher(updater, quit: { quits += 1 }) {
      asked.append($0.id)
      return answer
    }
    let ready = try #require(updater.readyToInstall)
    await relauncher.relaunch(for: ready, isConfirmed: false)
    #expect(quits == 0)
    #expect(updater.asides == 1)
    answer = 0
    await relauncher.relaunch(for: ready, isConfirmed: false)
    #expect(quits == 1)
    await relauncher.relaunch(for: ready, isConfirmed: true)
    #expect(quits == 2)
    #expect(asked == ["update-ready", "update-ready"])
    // Another one, ready since the quit began, was asked about by nobody.
    _ = relauncher.quitBegins()
    updater.readyToInstall = UpdateCandidate(version: "3.0.0", hostProtocol: 9)
    relauncher.applicationWillExit()
    #expect(updater.exits.last == [false, true])
  }

  private static func relauncher(
    _ updater: Updater, quit: @escaping @MainActor () -> Void,
    ask: @escaping @MainActor (WindowQuestion) async -> Int
  ) -> UpdateRelauncher {
    UpdateRelauncher(
      updater: updater,
      surroundings: UpdateRelauncher.Surroundings(
        situation: {
          UpdateRelaunchSituation(
            hostedRunningCount: 0, inProcessRunningCount: 0, quitBehavior: .ask,
            isRestoring: false, isPresentingModal: false, currentHostProtocol: 1, candidate: $0)
        }, ask: ask, quit: quit))
  }

  @Test("An update that cannot be put in place quits nothing")
  func notPrepared() async throws {
    let updater = Updater(1)
    updater.isPrepared = false
    var quits = 0
    let relauncher = Self.relauncher(updater, quit: { quits += 1 }) { $0.cancelAnswer }
    await relauncher.relaunch(for: try #require(updater.readyToInstall))
    #expect(quits == 0)
    #expect(relauncher.takeDecision() == nil)
  }
}
