import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

/// A `CFBundleVersion` as a release writes it: the commits of `main`, then `.1` for a final version,
/// which comes after the release candidate of the same commit. Compared number by number, as Sparkle,
/// WinSparkle and `AppcastKit.BuildNumber` do: `140` < `140.1` < `141`.
public struct UpdateBuild: Comparable, Sendable, CustomStringConvertible {
  public let numbers: [Int]
  public let description: String

  public init?(_ text: String) {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    let numbers = parts.compactMap { part in
      part.utf8.allSatisfy { (0x30...0x39).contains($0) } ? Int(part) : nil
    }
    guard !parts.isEmpty, numbers.count == parts.count else { return nil }
    self.numbers = numbers
    description = text
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    for index in 0..<max(lhs.numbers.count, rhs.numbers.count) {
      let left = index < lhs.numbers.count ? lhs.numbers[index] : 0
      let right = index < rhs.numbers.count ? rhs.numbers[index] : 0
      if left != right { return left < right }
    }
    return false
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

/// The feed of the Linux versions (#515), `appcast-linux.json`, written by `AppcastKit` beside the
/// Mac's: JSON, because the one XML parser of Foundation needs libxml2, which the packages do not
/// carry (ADR 0047, "Packages (#513)").
public struct UpdateFeed: Decodable, Sendable {
  /// A version and its AppImage.
  public struct Item: Decodable, Equatable, Sendable {
    public var version: String
    public var build: String
    /// `unstable` for a release candidate; none for a final version, offered to everyone.
    public var channel: String?
    public var hostProtocol: Int
    public var archive: URL
    public var length: Int64
    /// The archive's SHA-256, in hexadecimal.
    public var sha256: String
    /// The Ed25519 signature of `statement`, in base 64.
    public var edSignature: String
    /// What the release says of itself, in Markdown.
    public var notes: String?

    /// What is signed: not the archive alone, but what decides of it. An old archive, whose own
    /// signature stays good forever, cannot be offered again under a higher number, nor a version
    /// that could not take the agents back claim that it can. `Scripts/sign-desktop-update.py`
    /// writes the same lines.
    var statement: Data {
      Data(
        """
        polyvibe-update 1
        platform linux-x86_64
        version \(version)
        build \(build)
        hostProtocol \(hostProtocol)
        length \(length)
        sha256 \(sha256)

        """.utf8)
    }

    /// The release's page, where a copy that cannot replace itself sends the user. Never read from
    /// the feed, which could lead anywhere.
    var page: URL? {
      version.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7F && $0 != UInt8(ascii: "/") }
        ? URL(string: "https://github.com/hadrienl/polyvibe-dev/releases/tag/v\(version)") : nil
    }

    public func isSigned(by key: UpdateKey) -> Bool {
      guard let signature = Data(base64Encoded: edSignature) else { return false }
      return key.publicKey.isValidSignature(signature, for: statement)
    }
  }

  public var items: [Item]

  /// The version to offer a copy at `current`: the highest of its channel above it.
  /// `1.2.0-rc.1`: a version of the unstable channel alone.
  static func isCandidate(_ version: String) -> Bool { version.contains("-") }

  public func candidate(above current: UpdateBuild, unstable: Bool) -> Item? {
    var best: (item: Item, build: UpdateBuild)?
    for item in items {
      // The version is signed, the channel is not: a candidate said to be final stays one.
      let isFinal = item.channel == nil && !UpdateFeed.isCandidate(item.version)
      let isOffered = isFinal || (unstable && [nil, "unstable"].contains(item.channel))
      guard isOffered, let build = UpdateBuild(item.build), build > (best?.build ?? current)
      else { continue }
      best = (item, build)
    }
    return best?.item
  }
}

/// The key that proves an update is the maintainer's, carried by the package (`SUPublicEDKey`, as
/// on the Mac).
public struct UpdateKey: Sendable {
  let publicKey: Curve25519.Signing.PublicKey

  /// `nil` for what is not 32 bytes in base 64.
  public init?(base64 text: String) {
    guard let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: data)
    else { return nil }
    publicKey = key
  }
}

/// What a package says of itself in the `Info.plist` beside the program: its version, and what its
/// updates need. A build of the source has none.
public struct UpdatePackage: Sendable {
  public var version: String
  public var build: UpdateBuild
  public var publicKey: String?
  public var feed: URL?
  /// WinSparkle knows no channel: the feed that also has the release candidates is another one.
  public var unstableFeed: URL?

  public init(
    version: String, build: UpdateBuild, publicKey: String? = nil, feed: URL? = nil,
    unstableFeed: URL? = nil
  ) {
    self.version = version
    self.build = build
    self.publicKey = publicKey
    self.feed = feed
    self.unstableFeed = unstableFeed
  }

  public init?(information: [String: Any]?) {
    guard let version = information?["CFBundleShortVersionString"] as? String,
      let build = (information?["CFBundleVersion"] as? String).flatMap(UpdateBuild.init)
    else { return nil }
    func text(_ key: String) -> String? {
      (information?[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    self.init(
      version: version, build: build, publicKey: text("SUPublicEDKey"),
      feed: text("SUFeedURL").flatMap(Self.address),
      unstableFeed: text("PolyvibeUnstableFeedURL").flatMap(Self.address))
  }

  /// Over TLS, or on this very machine, for a test: what is downloaded is signed, but who looks for
  /// an update, and for which one, is nobody's business.
  static func address(_ text: String) -> URL? {
    URL(string: text).flatMap { isAllowed($0) ? $0 : nil }
  }

  static func isAllowed(_ url: URL) -> Bool {
    switch url.scheme?.lowercased() {
    case "https": url.host != nil
    case "http": ["127.0.0.1", "localhost"].contains(url.host ?? "")
    default: false
    }
  }
}
