import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeBrowser

@Suite("The aside in the session's web view (#677)", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct BrowserAsideTests {
  @Test("The tabs it opens are gathered in its group, and the agent's are not")
  func group() async throws {
    let server = try TestPageServer(pages: ["/": "<title>Page</title>"])
    defer { server.stop() }
    let workspace = BrowserWorkspace()
    workspace.asideGroupName = "Aparté"
    let session = SessionID()
    let open = { (caller: BrowserCaller, path: String) in
      _ = await BrowserCaller.$current.withValue(caller) {
        await workspace.run(
          tool: "tab_open", arguments: ["url": .string(server.url(path).absoluteString)],
          session: session)
      }
    }
    await open(.agent, "/")
    await open(.aside, "/?a")
    await open(.aside, "/?b")

    let browser = workspace.browser(for: session)
    let group = try #require(browser.groups.first)
    #expect(browser.groups.count == 1)
    #expect(browser.tabs.map(\.groupID) == [nil, group.id, group.id])
    #expect(browser.actionLog.records.map(\.caller).contains(.aside))
  }

  @Test("What a page it drives asks for is asked in its name, until the user takes the page over")
  func effects() async throws {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    let tab = workspace.open(
      URL(string: "https://github.com/o/r")!, in: session, openedBy: .agent, activate: false)
    BrowserCaller.$current.withValue(.aside) { workspace.willAct(on: tab) }
    let confirm = try #require(tab.confirmAgentEffect)
    let waiting = Task { @MainActor in await confirm(.download(filename: "a.zip"), tab) }
    while workspace.pendingRequests.isEmpty { await Task.yield() }
    #expect(workspace.pendingRequests.map(\.caller) == [.aside])
    workspace.cancelAsideRequests(of: session)
    #expect(await waiting.value == false)
  }

  @Test("Erasing it refuses what it waits for, and leaves the agent's questions")
  func revocation() async throws {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    let tab = workspace.open(
      URL(string: "https://github.com/o/r")!, in: session, openedBy: .agent, activate: false)
    let ask = { (caller: BrowserCaller) in
      Task { @MainActor in
        await BrowserCaller.$current.withValue(caller) {
          await workspace.ask(
            .act(tool: "page_click", target: "button", value: nil), tab: tab, in: session,
            grantKey: nil)
        }
      }
    }
    let aside = ask(.aside)
    let agent = ask(.agent)
    while workspace.pendingRequests.count < 2 { await Task.yield() }

    workspace.cancelAsideRequests(of: session)

    #expect(await aside.value.isAllowed == false)
    #expect(workspace.pendingRequests.map(\.caller) == [.agent])
    let left = try #require(workspace.pendingRequests.first)
    #expect(workspace.browser(for: session).refusedSites.isEmpty)
    workspace.answer(left, with: .allowOnce)
    #expect(await agent.value.isAllowed)
  }
}
