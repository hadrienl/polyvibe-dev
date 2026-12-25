import Foundation
import Testing
import VibeDomain
import WebKit

@testable import VibeBrowser

@Suite("Searching a page (#806)", .serialized)
@MainActor
struct BrowserPageFindTests {
  /// The paragraph the selection is in, and what is selected.
  private func selection(in tab: BrowserTabModel) async -> String {
    let script = """
      (() => { const s = getSelection(); return s.rangeCount && s.toString()
        ? s.anchorNode.parentNode.id + ':' + s.toString() : ''; })()
      """
    let value = try? await tab.webView?.evaluateJavaScript(
      script, in: nil, contentWorld: .defaultClient)
    return (value as? String) ?? "unread"
  }

  private func loadedTab(_ server: TestPageServer, _ path: String) async -> BrowserTabModel {
    let tab = BrowserTabModel(
      url: server.url(path), openedBy: .user,
      configuration: BrowserWebConfiguration(storeIdentifierFile: nil))
    tab.ensureWebView()
    await waitUntil("\(path) loaded") { tab.committedURL != nil && !tab.isLoading }
    return tab
  }

  @Test("Typing selects the first match, then next and previous go round the page")
  func findsMatches() async throws {
    let server = try TestPageServer(pages: [
      "/": "<p id=a>Alpha beta</p><p id=b>alpine</p><p id=c>ALPHA end</p>"
    ])
    let tab = await loadedTab(server, "/")
    let find = tab.find

    // One letter more, or less, stays on the match rather than skip to the next one.
    for (text, expected) in [("al", "a:Al"), ("alpha", "a:Alpha"), ("alp", "a:Alp")] {
      find.search(text)
      #expect(find.text == text)
      await waitUntil("\(text) selected") { await selection(in: tab) == expected }
    }
    await find.next()
    #expect(await selection(in: tab) == "b:alp")
    await find.next()
    #expect(await selection(in: tab) == "c:ALP")
    await find.next()
    #expect(await selection(in: tab) == "a:Alp")
    await find.previous()
    #expect(await selection(in: tab) == "c:ALP")
    #expect(!find.isNotFound)
    tab.discard()
  }

  @Test("A text that is nowhere is said so, until it changes or the page does")
  func saysNotFound() async throws {
    let server = try TestPageServer(pages: ["/": "<p id=a>Alpha</p>", "/other": "<p>zebra</p>"])
    let tab = await loadedTab(server, "/")
    let find = tab.find

    find.search("zebra")
    await waitUntil("zebra not found") { find.isNotFound }
    find.search("")
    await waitUntil("nothing looked for") { !find.isNotFound }

    find.show()
    find.search("zebra")
    await waitUntil("zebra not found again") { find.isNotFound }
    tab.load(server.url("/other"))
    await waitUntil("the other page") {
      tab.committedURL?.path == "/other" && !tab.isLoading && !find.isNotFound
    }
    // The bar and its text outlive the page.
    #expect(find.isShown)
    #expect(find.text == "zebra")
    await find.next()
    #expect(!find.isNotFound)
    tab.discard()
  }
}
