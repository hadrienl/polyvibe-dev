#if canImport(CLibsecret)
  import CLibsecret
  import Foundation
  import VibeApplication
  import VibeDomain

  /// The Secret Service through libsecret (#488): GNOME Keyring, KWallet or any other service the
  /// session runs. Items go to the default collection, the login keyring that the session unlocks,
  /// under the Mac's service and account as attributes.
  ///
  /// Whether a service answers is asked once per process. Without one, the stores below keep their
  /// secrets in memory until the application quits, and say so (`SecretKeeping.thisSessionOnly`):
  /// a secret is never written to a file instead.
  ///
  /// Any program of the user's session may read and write these items: the Secret Service has no
  /// access list naming this application alone, as the Mac's keychain has.
  public enum SecretServiceConnection {
    public static let answers: Bool = vibe_secret_service_answers() != 0

    static func store(_ secret: String, service: String, account: String, label: String) throws {
      var error: UnsafeMutablePointer<GError>?
      let stored = vibe_secret_store(service, account, label, secret, &error)
      try check(error)
      guard stored != 0 else { throw KeychainError(status: -1) }
    }

    static func lookup(service: String, account: String) throws -> String? {
      var error: UnsafeMutablePointer<GError>?
      let secret = vibe_secret_lookup(service, account, &error)
      defer { if let secret { secret_password_free(secret) } }
      try check(error)
      return secret.map { String(cString: $0) }
    }

    static func clear(service: String, account: String) throws {
      var error: UnsafeMutablePointer<GError>?
      // `false` with no error: there was nothing to clear.
      _ = vibe_secret_clear(service, account, &error)
      try check(error)
    }

    /// The error's code alone: its message is libsecret's or D-Bus's, never the secret, but the
    /// code is all a diagnostic needs.
    private static func check(_ error: UnsafeMutablePointer<GError>?) throws {
      guard let error else { return }
      let code = error.pointee.code
      g_error_free(error)
      throw KeychainError(status: code == 0 ? -1 : code)
    }
  }

  /// The secrets of the endpoints in the Secret Service, in memory when none answers.
  public final class LibsecretEndpointSecretStore: EndpointSecretStore, @unchecked Sendable {
    public static let defaultService = "com.hadrienl.VibeManager.endpoint"

    private let service: String
    private let durable: Bool
    private let memory = InMemoryEndpointSecretStore()

    /// `service` apart for tests and for isolated copies of the application. `serviceAnswers` is
    /// the connection's own answer; a test gives `false` to see the fallback.
    public init(
      service: String = LibsecretEndpointSecretStore.defaultService,
      serviceAnswers: Bool = SecretServiceConnection.answers
    ) {
      self.service = service
      durable = serviceAnswers
    }

    public var keeping: SecretKeeping { durable ? .durable : .thisSessionOnly }

    public func secret(for endpoint: EndpointID) throws -> String? {
      guard durable else { return memory.secret(for: endpoint) }
      return try mapped {
        try SecretServiceConnection.lookup(service: service, account: account(endpoint))
      }
    }

    public func setSecret(_ secret: String, for endpoint: EndpointID) throws {
      guard durable else { return memory.setSecret(secret, for: endpoint) }
      try mapped {
        try SecretServiceConnection.store(
          secret, service: service, account: account(endpoint), label: "Polyvibe endpoint")
      }
    }

    public func removeSecret(for endpoint: EndpointID) throws {
      guard durable else { return memory.removeSecret(for: endpoint) }
      try mapped {
        try SecretServiceConnection.clear(service: service, account: account(endpoint))
      }
    }

    private func account(_ endpoint: EndpointID) -> String {
      endpoint.rawValue.uuidString
    }

    private func mapped<T>(_ body: () throws -> T) throws -> T {
      do {
        return try body()
      } catch let error as KeychainError {
        throw EndpointSecretError.keychain(status: error.status)
      }
    }
  }

  /// The sites always allowed in the web view, as one item of the Secret Service; in memory when
  /// none answers.
  ///
  /// The Mac's vault reads its item only when the item's access list trusts this application alone.
  /// The Secret Service has no such list: any program of the session may write the item, as it may
  /// write the web view's cookies. What it holds is read as it is (ADR 0047).
  public final class LibsecretBrowserGrantVault: BrowserGrantVault, @unchecked Sendable {
    public let service: String
    public let account: String
    private let durable: Bool
    private let memory = InMemoryBrowserGrantVault()

    public init(
      service: String, account: String, serviceAnswers: Bool = SecretServiceConnection.answers
    ) {
      self.service = service
      self.account = account
      durable = serviceAnswers
    }

    public var keeping: SecretKeeping { durable ? .durable : .thisSessionOnly }

    public func open() throws -> BrowserGrantVaultContent {
      guard durable else { return try memory.open() }
      if let sites = try SecretServiceConnection.lookup(service: service, account: account) {
        return .sites(Data(sites.utf8))
      }
      try save(Data("[]".utf8))
      return .sites(Data("[]".utf8))
    }

    public func save(_ data: Data) throws {
      guard durable else { return try memory.save(data) }
      try SecretServiceConnection.store(
        String(decoding: data, as: UTF8.self), service: service, account: account,
        label: "Polyvibe — sites always allowed in the web view")
    }
  }
#endif
