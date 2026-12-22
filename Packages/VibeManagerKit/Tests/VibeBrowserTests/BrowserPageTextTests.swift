import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeBrowser

@Suite("The text of the pages, for Open Quickly (#811)", .serialized)
@MainActor
struct BrowserPageTextTests {
  @MainActor private final class Heard {
    var texts: [BrowserTabID: String] = [:]
    var released: [SessionID] = []
    var clearings = 0

    func hear(_ change: BrowserPageTextChange) {
      switch change {
      case .read(let text, let tab, _): texts[tab] = text
      case .closed(let tab): texts[tab] = nil
      case .released(let session):
        released.append(session)
        texts = [:]
      case .cleared:
        clearings += 1
        texts = [:]
      }
    }
  }

  @Test("A page is read once loaded, again when asked, and forgotten with its tab")
  func readsPages() async throws {
    let server = try TestPageServer(pages: [
      "/": "<title>Home</title><p id=p>first words</p><script>var secret = 1</script>"
    ])
    let workspace = BrowserWorkspace()
    let heard = Heard()
    workspace.pageTextDidChange = { heard.hear($0) }
    let session = SessionID()
    let tab = workspace.open(server.url("/"), in: session, openedBy: .user)
    await waitUntil("the page read") { heard.texts[tab.id] == "first words" }

    // Changed by its script, without loading.
    _ = try await tab.webView?.evaluateJavaScript("document.getElementById('p').innerText = 'then'")
    await workspace.refreshPageText(of: session)
    #expect(heard.texts[tab.id] == "then")

    workspace.close(tab.id, in: session)
    #expect(heard.texts.isEmpty)
    await workspace.readPageText(of: tab, in: session)
    #expect(heard.texts.isEmpty)
  }

  @Test("An archived session's pages and cleared data are forgotten")
  func forgets() async throws {
    let server = try TestPageServer(pages: ["/": "<p>words</p>"])
    let workspace = BrowserWorkspace()
    let heard = Heard()
    workspace.pageTextDidChange = { heard.hear($0) }
    let session = SessionID()
    let tab = workspace.open(server.url("/"), in: session, openedBy: .user)
    await waitUntil("the page read") { heard.texts[tab.id] == "words" }

    await workspace.clearBrowsingData()
    #expect(heard.clearings == 1)
    #expect(heard.texts.isEmpty)

    workspace.release(session)
    #expect(heard.released == [session])
    await workspace.refreshPageText(of: session)
    #expect(heard.texts.isEmpty)
  }

  @Test("Nobody listening, no page is read")
  func readsNothingUnheard() async throws {
    let server = try TestPageServer(pages: ["/": "<p>words</p>"])
    let workspace = BrowserWorkspace()
    let tab = workspace.open(server.url("/"), in: SessionID(), openedBy: .user)
    await waitUntil("the page loaded") { tab.committedURL != nil && !tab.isLoading }
    #expect(workspace.pageTextTasks.isEmpty)
  }
}
