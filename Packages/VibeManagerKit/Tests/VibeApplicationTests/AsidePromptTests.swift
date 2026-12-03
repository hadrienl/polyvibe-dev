import Foundation
import Testing
import VibeDomain

@testable import VibeApplication

@Suite("What an aside's agent is asked (#677)")
struct AsidePromptTests {
  private func prompt(
    quote: ReplyQuote? = nil, pending: [AgentRequestContent] = [],
    earlier: [AsidePrompt.Exchange] = [], hasWebView: Bool = false
  ) -> String {
    AsidePrompt.text(
      question: "Why?", quote: quote, pending: pending, earlier: earlier,
      workingDirectoryPath: "/tmp/project", artifactsDirectory: URL(fileURLWithPath: "/tmp/aside"),
      hasWebView: hasWebView)
  }

  @Test("The question comes last, after where it may read and write")
  func question() {
    let text = prompt()
    #expect(text.hasSuffix("The user's question:\n\nWhy?"))
    #expect(text.contains("/tmp/project"))
    #expect(text.contains("/tmp/aside"))
    #expect(!text.contains("tab_open"))
    #expect(prompt(hasWebView: true).contains("tab_open"))
  }

  @Test("What was already said, and the quoted passage, are told again")
  func context() {
    let text = prompt(
      quote: ReplyQuote(excerpt: "the passage", author: .agent, date: nil),
      earlier: [AsidePrompt.Exchange(question: "First?", answer: "One.")])
    #expect(text.contains("User: First?\n\nYou: One."))
    #expect(text.contains("the passage"))
  }

  @Test("An unanswered plan is told, whatever the conversation's file holds")
  func pending() {
    #expect(
      prompt(pending: [
        .plan(excerpt: "1. Rename", isComplete: true), .plan(excerpt: "Other", isComplete: true),
      ]).contains(
        "not answered yet:\n\nA plan to approve:\n1. Rename\n\n---\n\nAlso waiting for them"))
    #expect(!prompt().contains("has not answered yet"))
  }
}

extension AsidePromptTests {
  @Test("An aside's process is let in as the aside of its session")
  func caller() {
    let session = SessionID()
    let start = ProcessStartTime(seconds: 10, microseconds: 0)
    let processes = [
      SessionProcess(
        sessionID: session, processIdentifier: 100, startedAt: start, caller: .aside)
    ]
    let lineage = [
      ProcessLineageEntry(
        processIdentifier: 100, parentProcessIdentifier: 1, startedAt: start)
    ]
    #expect(
      BrowserChannelAuthorizer.process(of: lineage, among: processes)?.caller == .aside)
    #expect(BrowserCaller.current == .agent)
  }

  @Test("A read by the aside is not counted with the agent's")
  func log() {
    func record(_ caller: BrowserCaller) -> BrowserActionRecord {
      BrowserActionRecord(
        date: Date(), tool: "page_read", origin: "localhost", target: "", decision: .automatic,
        succeeded: true, caller: caller)
    }
    var log = BrowserActionLog()
    for caller in [BrowserCaller.agent, .aside, .aside] { log.append(record(caller), isRead: true) }
    #expect(log.records.map(\.caller) == [nil, .aside])
    #expect(log.records.map(\.count) == [1, 2])
  }
}
