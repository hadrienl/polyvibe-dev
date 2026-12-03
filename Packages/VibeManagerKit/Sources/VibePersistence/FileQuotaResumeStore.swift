import Foundation
import VibeApplication
import VibeDomain

/// The sessions that wait for their account's quota (#681), in `quota-waits.json` beside the store.
public actor FileQuotaResumeStore: QuotaResumeStore {
  private let document: JSONDocument<[String: QuotaWait]>

  public init(directory: URL) {
    document = JSONDocument(
      url: directory.appendingPathComponent("quota-waits.json", isDirectory: false))
  }

  public func waits() -> [SessionID: QuotaWait] {
    Dictionary(
      (document.read() ?? [:]).compactMap { key, wait in
        UUID(uuidString: key).map { (SessionID(rawValue: $0), wait) }
      },
      uniquingKeysWith: { first, _ in first })
  }

  public func setWait(_ wait: QuotaWait?, for session: SessionID) {
    var stored = document.read() ?? [:]
    stored[session.rawValue.uuidString] = wait
    document.write(stored)
  }
}
