import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibePersistence

private let environment = ProcessInfo.processInfo.environment

/// The secrets outside the Mac (#488): Windows' Credential Manager, the Secret Service on Linux.
///
/// Each test uses a service of its own and removes what it wrote. The Linux ones that need a
/// Secret Service run where the CI started one, unlocked, in a D-Bus session
/// (`VIBE_SECRET_SERVICE=1`); the one without runs where none answers (`VIBE_SECRET_SERVICE=0`).
@Suite("The secrets in the system's keychain, outside the Mac")
struct SystemSecretStoreTests {
  /// A value no file of the data folder may hold.
  private static func canary() -> String {
    "sk-VIBE-CANARY-\(UUID().uuidString)"
  }

  private static func testService() -> String {
    "com.hadrienl.VibeManager.tests.\(UUID().uuidString)"
  }

  /// Whether `canary` is in a file under `folder`, in UTF-8 or UTF-16 — Windows' own encoding.
  private static func found(_ canary: String, under folder: URL) -> [String] {
    let needles = [Data(canary.utf8), canary.data(using: .utf16LittleEndian) ?? Data()]
    let files =
      FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL } ?? []
    return files.compactMap { file in
      guard let data = try? Data(contentsOf: file) else { return nil }
      return needles.contains { data.range(of: $0) != nil } ? file.lastPathComponent : nil
    }
  }

  private static func dataFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeSecrets-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// What every store must do: keep, replace, forget, and forget again without complaint.
  private static func keepsReplacesAndForgets(_ store: any EndpointSecretStore) throws {
    let endpoint = EndpointID()
    defer { try? store.removeSecret(for: endpoint) }
    #expect(try store.secret(for: endpoint) == nil)
    try store.setSecret("first", for: endpoint)
    #expect(try store.secret(for: endpoint) == "first")
    try store.setSecret("second", for: endpoint)
    #expect(try store.secret(for: endpoint) == "second")
    #expect(store.hasSecret(for: endpoint))
    try store.removeSecret(for: endpoint)
    #expect(try store.secret(for: endpoint) == nil)
    try store.removeSecret(for: endpoint)
  }

  /// An endpoint saved with its secret: the secret is in the store, and nowhere in the data folder.
  private static func noSecretOnDisk(_ store: any EndpointSecretStore) async throws {
    let folder = try dataFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let endpoint = Endpoint(
      name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", wireProtocol: .chatCompletions)
    let secret = canary()
    try store.setSecret(secret, for: endpoint.id)
    defer { try? store.removeSecret(for: endpoint.id) }
    try await FileEndpointRepository(storeURL: folder.appendingPathComponent("endpoints.json"))
      .save([endpoint])

    #expect(try store.secret(for: endpoint.id) == secret)
    #expect(found(secret, under: folder).isEmpty)
  }

  #if os(Windows)
    @Test("The Credential Manager keeps, replaces and forgets a secret")
    func credentialManager() throws {
      let store = CredentialManagerEndpointSecretStore(service: Self.testService())
      #expect(store.keeping == .durable)
      try Self.keepsReplacesAndForgets(store)
    }

    @Test(
      "A value longer than a credential holds is kept in parts, and a shorter one leaves none",
      arguments: [WindowsCredentials.partSize - 1, WindowsCredentials.partSize * 2 + 7])
    func longValues(length: Int) throws {
      let target = "\(Self.testService())/long"
      defer { try? WindowsCredentials.delete(target) }
      let long = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 * 31 + 7) })
      try WindowsCredentials.write(long, to: target, comment: "Polyvibe test")
      #expect(try WindowsCredentials.read(target) == long)

      try WindowsCredentials.write(Data("short".utf8), to: target, comment: "Polyvibe test")
      #expect(try WindowsCredentials.read(target) == Data("short".utf8))
      #expect(try WindowsCredentials.read("\(target)#1") == nil)
      try WindowsCredentials.delete(target)
      #expect(try WindowsCredentials.read(target) == nil)
    }

    @Test("A value whose parts are not all of one write is refused, never joined")
    func mixedParts() throws {
      let target = "\(Self.testService())/mixed"
      defer { try? WindowsCredentials.delete(target) }
      let length = WindowsCredentials.partSize * 2 + 7
      let long = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 * 31 + 7) })
      try WindowsCredentials.write(long, to: target, comment: "Polyvibe test")
      // A second part in place of the first's, as a write that failed half way would leave it.
      try WindowsCredentials.write(
        Data(repeating: 0x2A, count: 40), to: "\(target)#1", comment: "Polyvibe test")
      #expect(throws: KeychainError.self) { try WindowsCredentials.read(target) }
    }

    @Test("No secret is written to the data folder")
    func credentialManagerLeavesNoFile() async throws {
      try await Self.noSecretOnDisk(
        CredentialManagerEndpointSecretStore(service: Self.testService()))
    }

    @Test("The sites always allowed are made empty, then kept, in the Credential Manager")
    func browserGrants() throws {
      let vault = CredentialManagerBrowserGrantVault(
        service: Self.testService(), account: "default")
      defer { try? WindowsCredentials.delete("\(vault.service)/\(vault.account)") }
      #expect(try vault.open() == .sites(Data("[]".utf8)))
      let sites = Data(#"["github.com","localhost:3000"]"#.utf8)
      try vault.save(sites)
      #expect(try vault.open() == .sites(sites))
    }
  #endif

  #if canImport(CLibsecret)
    @Test(
      "The Secret Service keeps, replaces and forgets a secret",
      .enabled(if: environment["VIBE_SECRET_SERVICE"] == "1"))
    func secretService() throws {
      #expect(SecretServiceConnection.answers)
      let store = LibsecretEndpointSecretStore(service: Self.testService())
      #expect(store.keeping == .durable)
      try Self.keepsReplacesAndForgets(store)
    }

    @Test(
      "No secret is written to the data folder",
      .enabled(if: environment["VIBE_SECRET_SERVICE"] == "1"))
    func secretServiceLeavesNoFile() async throws {
      try await Self.noSecretOnDisk(LibsecretEndpointSecretStore(service: Self.testService()))
    }

    @Test(
      "The sites always allowed are made empty, then kept, in the Secret Service",
      .enabled(if: environment["VIBE_SECRET_SERVICE"] == "1"))
    func browserGrants() throws {
      let vault = LibsecretBrowserGrantVault(service: Self.testService(), account: "default")
      defer { try? SecretServiceConnection.clear(service: vault.service, account: vault.account) }
      #expect(try vault.open() == .sites(Data("[]".utf8)))
      let sites = Data(#"["github.com","localhost:3000"]"#.utf8)
      try vault.save(sites)
      #expect(try vault.open() == .sites(sites))
    }

    @Test(
      "Without a Secret Service, secrets live in memory, said so, and in no file of the home folder",
      .enabled(if: environment["VIBE_SECRET_SERVICE"] == "0"))
    func withoutSecretService() async throws {
      #expect(!SecretServiceConnection.answers)
      let store = LibsecretEndpointSecretStore(service: Self.testService())
      #expect(store.keeping == .thisSessionOnly)
      #expect(store.keeping.notice?.isEmpty == false)
      try Self.keepsReplacesAndForgets(store)

      let endpoint = EndpointID()
      let secret = Self.canary()
      try store.setSecret(secret, for: endpoint)
      #expect(try store.secret(for: endpoint) == secret)
      #expect(Self.found(secret, under: URL(fileURLWithPath: NSHomeDirectory())).isEmpty)
      #expect(Self.found(secret, under: FileManager.default.temporaryDirectory).isEmpty)
      // Gone with the process: a store made again knows nothing of it.
      #expect(
        try LibsecretEndpointSecretStore(service: Self.testService()).secret(for: endpoint) == nil)

      let vault = LibsecretBrowserGrantVault(service: Self.testService(), account: "default")
      #expect(vault.keeping == .thisSessionOnly)
      try vault.save(Data(#"["github.com"]"#.utf8))
      #expect(try vault.open() == .sites(Data(#"["github.com"]"#.utf8)))
    }
  #endif

  #if !canImport(Darwin)
    /// A secret written by one process and read by another, after the keychain itself was
    /// restarted (#488): the CI writes with `VIBE_SECRET_PHASE=write`, stops the Secret Service
    /// on Linux, starts it again, then reads with `VIBE_SECRET_PHASE=read`. The phase that reads
    /// removes what the other wrote.
    @Test(
      "A secret written by another process is read back, and is in no file of the data folder",
      .enabled(if: environment["VIBE_SECRET_PHASE"] != nil))
    func acrossProcesses() async throws {
      let phase = try #require(environment["VIBE_SECRET_PHASE"])
      let secret = try #require(environment["VIBE_SECRET_CANARY"])
      let folder = URL(
        fileURLWithPath: try #require(environment["VIBE_SECRET_DATA_FOLDER"]),
        isDirectory: true)
      let endpoint = EndpointID(
        rawValue: try #require(UUID(uuidString: environment["VIBE_SECRET_ID"] ?? "")))
      #if os(Windows)
        let store = CredentialManagerEndpointSecretStore(
          service: "com.hadrienl.VibeManager.ci")
      #else
        #expect(SecretServiceConnection.answers)
        let store = LibsecretEndpointSecretStore(service: "com.hadrienl.VibeManager.ci")
      #endif
      let repository = FileEndpointRepository(
        storeURL: folder.appendingPathComponent("endpoints.json"))
      let endpointFile = Endpoint(
        id: endpoint, name: "CI", baseURL: "https://example.invalid/v1",
        wireProtocol: .chatCompletions)

      switch phase {
      case "write":
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await repository.save([endpointFile])
        try store.setSecret(secret, for: endpoint)
      case "read":
        #expect(try await repository.endpoints() == [endpointFile])
        #expect(try store.secret(for: endpoint) == secret)
        #expect(Self.found(secret, under: folder).isEmpty)
        try store.removeSecret(for: endpoint)
        #expect(try store.secret(for: endpoint) == nil)
      default:
        Issue.record("Unknown phase \(phase)")
      }
    }
  #endif
}
