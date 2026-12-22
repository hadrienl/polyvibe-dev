import AppKit
import Foundation
import VibeApplication
import VibeDomain
import WebKit

/// Where downloads go, and whether they may: the Downloads folder, under a name that does not
/// overwrite anything, once asked when the tab is the agent's; every file then carries macOS's
/// quarantine, with where it came from (#241).
@MainActor
final class BrowserDownloads: NSObject, WKDownloadDelegate {
  static let shared = BrowserDownloads()

  private struct Tracked {
    /// Kept so that its identity is not given to another download while this one is listed.
    let download: WKDownload
    weak var tab: BrowserTabModel?
    /// Decided when the download starts, not when its answer arrives: the server chooses when
    /// that is, and the tab may be closed or taken back meanwhile.
    let asks: Bool
    let page: URL?
    var destination: URL?
  }

  /// Where files are saved: the user's Downloads folder, another one in tests.
  var folder: @MainActor () -> URL = {
    BrowserDownloadNames.folder
  }
  /// The downloads under way, by identity: a `WKDownload` holds its delegate weakly, this object
  /// is what keeps the tab and the page each one came from.
  private var tracked: [ObjectIdentifier: Tracked] = [:]

  /// How many downloads are started and not yet saved, refused or failed.
  var underWay: Int { tracked.count }

  func track(_ download: WKDownload, from tab: BrowserTabModel, page: URL?) {
    tracked[ObjectIdentifier(download)] = Tracked(
      download: download, tab: tab, asks: tab.asksBeforeEffects, page: page)
    download.delegate = self
  }

  private func entry(for download: WKDownload) -> Tracked? {
    guard let entry = tracked[ObjectIdentifier(download)], entry.download === download else {
      return nil
    }
    return entry
  }

  func download(
    _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String
  ) async -> URL? {
    let key = ObjectIdentifier(download)
    let name = Self.safeName(suggestedFilename)
    guard let entry = entry(for: download) else { return nil }
    if entry.asks {
      // A tab closed before the answer arrived cannot show the question: the download is refused.
      guard let tab = entry.tab, !tab.isClosed, let confirm = tab.confirmAgentEffect,
        await confirm(.download(filename: name), tab), !tab.isClosed
      else {
        tracked[key] = nil
        return nil
      }
    }
    let destination = Self.freeName(for: name, in: folder())
    tracked[key]?.destination = destination
    return destination
  }

  func downloadDidFinish(_ download: WKDownload) {
    guard let done = entry(for: download) else { return }
    tracked[ObjectIdentifier(download)] = nil
    guard let destination = done.destination else { return }
    do {
      try Self.quarantine(destination, from: download.originalRequest?.url, page: done.page)
    } catch {
      done.tab?.record(
        console: BrowserConsoleEntry(
          level: .warn,
          text: "Could not mark \(destination.lastPathComponent) as downloaded: \(error)"))
    }
  }

  func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
    if entry(for: download) != nil { tracked[ObjectIdentifier(download)] = nil }
  }

  static func safeName(_ suggested: String) -> String {
    BrowserDownloadNames.safeName(suggested)
  }

  static func freeName(for name: String, in folder: URL) -> URL {
    BrowserDownloadNames.freeName(for: name, in: folder)
  }

  /// What the quarantine says of a file: a web download, by this application, from that address
  /// and page — when they are ones a person could open again. A `data:` address is the file
  /// itself, possibly megabytes, and a `blob:` one means nothing once the page is gone.
  static func quarantineProperties(address: URL?, page: URL?) -> [String: Any] {
    var properties: [String: Any] = [
      kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
      kLSQuarantineAgentNameKey as String: "Polyvibe",
    ]
    func kept(_ url: URL?) -> URL? {
      guard let url, ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else {
        return nil
      }
      return url
    }
    if let address = kept(address) { properties[kLSQuarantineDataURLKey as String] = address }
    if let page = kept(page) { properties[kLSQuarantineOriginURLKey as String] = page }
    return properties
  }

  /// Marks a file as downloaded from the web: Gatekeeper checks it before it is opened, and names
  /// where it came from. WebKit marks it too, without saying where from; this does not rely on it.
  static func quarantine(_ file: URL, from address: URL?, page: URL?) throws {
    var values = URLResourceValues()
    values.quarantineProperties = quarantineProperties(address: address, page: page)
    var file = file
    try file.setResourceValues(values)
  }
}
