#if os(Windows)
  import Foundation
  import VibeApplication
  import VibeDomain
  import WinSDK

  /// Generic credentials of Windows' Credential Manager (#488): the user's, encrypted by Windows
  /// with the user's logon, kept on this computer only (`CRED_PERSIST_LOCAL_MACHINE`, as the Mac's
  /// items are `ThisDeviceOnly`), never in a file of the data folder.
  ///
  /// A credential holds at most 2,560 bytes (`CRED_MAX_CREDENTIAL_BLOB_SIZE`). A longer value is
  /// cut in parts: the first, under the target itself, begins with the number of parts, the value's
  /// length and its CRC-32, the others are `<target>#1`, `<target>#2`… The parts after the first
  /// are written first, the first last. A value read back whole is checked against its length and
  /// CRC: parts of a write that failed half way, or read while one was under way, are refused
  /// rather than joined to the parts of another value.
  ///
  /// Windows gives any program the user runs the same access to these credentials: unlike the Mac's
  /// keychain, no access list names this application alone.
  enum WindowsCredentials {
    /// `CRED_MAX_CREDENTIAL_BLOB_SIZE`.
    static let partSize = 5 * 512
    /// The number of parts, the length and the CRC-32, at the start of the first part.
    private static let headerSize = 1 + 4 + 4

    static func read(_ target: String) throws -> Data? {
      guard let first = try readOne(target) else { return nil }
      guard first.count >= headerSize, first[0] >= 1 else {
        throw KeychainError(status: Int32(ERROR_INVALID_DATA))
      }
      let count = Int(first[0])
      let length = little(first[1..<5])
      let crc = little(first[5..<9])
      var data = Data(first.dropFirst(headerSize))
      for index in 1..<count {
        guard let part = try readOne("\(target)#\(index)") else {
          throw KeychainError(status: Int32(ERROR_INVALID_DATA))
        }
        data.append(contentsOf: part)
      }
      guard data.count == Int(length), CRC32.checksum(data) == crc else {
        throw KeychainError(status: Int32(ERROR_INVALID_DATA))
      }
      return data
    }

    static func write(_ data: Data, to target: String, comment: String) throws {
      let bytes = [UInt8](data)
      // The first part gives its first bytes to the header.
      var parts = [Array(bytes.prefix(partSize - headerSize))]
      var start = partSize - headerSize
      while start < bytes.count {
        parts.append(Array(bytes[start..<min(start + partSize, bytes.count)]))
        start += partSize
      }
      guard parts.count <= Int(UInt8.max) else {
        throw KeychainError(status: Int32(ERROR_INVALID_PARAMETER))
      }
      for (index, part) in parts.enumerated().dropFirst() {
        try writeOne(part, to: "\(target)#\(index)", comment: comment)
      }
      let header =
        [UInt8(parts.count)] + littleBytes(UInt32(bytes.count)) + littleBytes(CRC32.checksum(data))
      try writeOne(header + parts[0], to: target, comment: comment)
      // The parts a longer value left behind.
      var stale = parts.count
      while try deleteOne("\(target)#\(stale)") { stale += 1 }
    }

    private static func little(_ bytes: ArraySlice<UInt8>) -> UInt32 {
      bytes.reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func littleBytes(_ value: UInt32) -> [UInt8] {
      (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    static func delete(_ target: String) throws {
      _ = try deleteOne(target)
      var index = 1
      while try deleteOne("\(target)#\(index)") { index += 1 }
    }

    private static func readOne(_ target: String) throws -> [UInt8]? {
      var credential: PCREDENTIALW?
      let (found, error) = target.withCString(encodedAs: UTF16.self) { name in
        let found = CredReadW(name, DWORD(CRED_TYPE_GENERIC), 0, &credential)
        return (found, found ? 0 : GetLastError())
      }
      guard found, let credential else {
        if error == DWORD(ERROR_NOT_FOUND) { return nil }
        throw KeychainError(status: Int32(bitPattern: error))
      }
      defer { CredFree(credential) }
      let size = Int(credential.pointee.CredentialBlobSize)
      guard size > 0, let blob = credential.pointee.CredentialBlob else { return [] }
      return [UInt8](UnsafeBufferPointer(start: blob, count: size))
    }

    private static func writeOne(_ blob: [UInt8], to target: String, comment: String) throws {
      var blob = blob
      defer {
        // The copy made for the call does not stay in memory longer than it.
        for index in blob.indices { blob[index] = 0 }
      }
      let (written, error) = target.withCString(encodedAs: UTF16.self) { name in
        comment.withCString(encodedAs: UTF16.self) { text in
          blob.withUnsafeMutableBufferPointer { bytes in
            var credential = CREDENTIALW()
            credential.`Type` = DWORD(CRED_TYPE_GENERIC)
            credential.TargetName = UnsafeMutablePointer(mutating: name)
            credential.Comment = UnsafeMutablePointer(mutating: text)
            credential.CredentialBlobSize = DWORD(bytes.count)
            credential.CredentialBlob = bytes.baseAddress
            credential.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
            let written = CredWriteW(&credential, 0)
            return (written, written ? 0 : GetLastError())
          }
        }
      }
      guard written else { throw KeychainError(status: Int32(bitPattern: error)) }
    }

    /// Whether there was one to delete.
    private static func deleteOne(_ target: String) throws -> Bool {
      let (deleted, error) = target.withCString(encodedAs: UTF16.self) { name in
        let deleted = CredDeleteW(name, DWORD(CRED_TYPE_GENERIC), 0)
        return (deleted, deleted ? 0 : GetLastError())
      }
      if deleted { return true }
      if error == DWORD(ERROR_NOT_FOUND) { return false }
      throw KeychainError(status: Int32(bitPattern: error))
    }
  }

  /// The secrets of the endpoints in Windows' Credential Manager: one generic credential per
  /// endpoint, `<service>/<endpoint>`, the service the Mac's keychain uses.
  public struct CredentialManagerEndpointSecretStore: EndpointSecretStore {
    public static let defaultService = "com.hadrienl.VibeManager.endpoint"

    private let service: String

    /// `service` apart for tests and for isolated copies of the application.
    public init(service: String = CredentialManagerEndpointSecretStore.defaultService) {
      self.service = service
    }

    private func target(for endpoint: EndpointID) -> String {
      "\(service)/\(endpoint.rawValue.uuidString)"
    }

    public func secret(for endpoint: EndpointID) throws -> String? {
      try mapped { try WindowsCredentials.read(target(for: endpoint)) }
        .map { String(decoding: $0, as: UTF8.self) }
    }

    public func setSecret(_ secret: String, for endpoint: EndpointID) throws {
      try mapped {
        try WindowsCredentials.write(
          Data(secret.utf8), to: target(for: endpoint), comment: "Polyvibe endpoint")
      }
    }

    public func removeSecret(for endpoint: EndpointID) throws {
      try mapped { try WindowsCredentials.delete(target(for: endpoint)) }
    }

    private func mapped<T>(_ body: () throws -> T) throws -> T {
      do {
        return try body()
      } catch let error as KeychainError {
        throw EndpointSecretError.keychain(status: error.status)
      }
    }
  }

  /// The sites always allowed in the web view, as one credential of the Credential Manager.
  ///
  /// The Mac's vault reads its item only when the item's access list trusts this application alone.
  /// Windows has no such list: any program of the user's may write the credential, as it may write
  /// the web view's cookies. What it holds is read as it is (ADR 0047).
  public struct CredentialManagerBrowserGrantVault: BrowserGrantVault {
    public let service: String
    public let account: String

    public init(service: String, account: String) {
      self.service = service
      self.account = account
    }

    private var target: String { "\(service)/\(account)" }

    public func open() throws -> BrowserGrantVaultContent {
      if let data = try WindowsCredentials.read(target) { return .sites(data) }
      try save(Data("[]".utf8))
      return .sites(Data("[]".utf8))
    }

    public func save(_ data: Data) throws {
      try WindowsCredentials.write(
        data, to: target, comment: "Polyvibe — sites always allowed in the web view")
    }
  }
#endif
