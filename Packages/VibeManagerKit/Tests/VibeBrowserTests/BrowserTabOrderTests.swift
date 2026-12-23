import Foundation
import Testing
import VibeDomain

@testable import VibeBrowser

@Suite("Where new tabs go (#186)")
@MainActor
struct BrowserTabOrderTests {
  private func url(_ name: String) -> URL { URL(string: "about:blank#\(name)")! }

  @Test("Tabs opened from a tab line up after it, in the order they were opened")
  func lineUpAfterTheirOpener() {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    let a = workspace.open(url("a"), in: session, openedBy: .user)
    let z = workspace.open(url("z"), in: session, openedBy: .user)
    workspace.browser(for: session).activate(a.id)
    for name in ["1", "2", "3"] {
      workspace.open(url(name), in: session, openedBy: .user, activate: false, from: a.id)
    }
    let browser = workspace.browser(for: session)
    #expect(browser.tabs.map(\.url) == [url("a"), url("1"), url("2"), url("3"), url("z")])
    #expect(browser.activeTab?.id == a.id)
    _ = z
  }

  @Test("Turning to another tab ends the run: the next one follows its opener again")
  func turningToATabEndsTheRun() {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    let a = workspace.open(url("a"), in: session, openedBy: .user)
    workspace.open(url("1"), in: session, openedBy: .user, activate: false, from: a.id)
    let browser = workspace.browser(for: session)
    let one = browser.tabs[1]
    browser.activate(one.id)
    browser.activate(a.id)
    workspace.open(url("2"), in: session, openedBy: .user, activate: false, from: a.id)
    #expect(browser.tabs.map(\.url) == [url("a"), url("2"), url("1")])
  }

  @Test("A tab only placed after another — a terminal's link — does not start a run")
  func placedIsNotOpened() {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    let a = workspace.open(url("a"), in: session, openedBy: .user)
    workspace.open(url("t"), in: session, openedBy: .terminalLink)
    workspace.browser(for: session).activate(a.id)
    workspace.open(url("1"), in: session, openedBy: .user, activate: false, from: a.id)
    #expect(
      workspace.browser(for: session).tabs.map(\.url) == [url("a"), url("1"), url("t")])
  }

  @Test("Opened in front, the new tab is the one shown")
  func inFront() {
    let workspace = BrowserWorkspace()
    let session = SessionID()
    let a = workspace.open(url("a"), in: session, openedBy: .user)
    let b = workspace.open(url("b"), in: session, openedBy: .user, activate: true, from: a.id)
    #expect(workspace.browser(for: session).activeTab?.id == b.id)
  }
}
