import Foundation
import Testing
import VibeApplication

@Suite("When a session stopped at its account's limit goes on (#681)")
struct QuotaResumeRulesTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func window(
    _ id: String, _ kind: QuotaWindow.Kind, used: Double = 1, in seconds: TimeInterval?
  ) -> QuotaWindow {
    QuotaWindow(
      id: id, kind: kind, usedFraction: used, resetsAt: seconds.map(now.addingTimeInterval))
  }

  private func quota(_ windows: QuotaWindow...) -> AccountQuota {
    AccountQuota(windows: windows, measuredAt: now)
  }

  private func wait(_ quota: AccountQuota?) -> QuotaWait? {
    QuotaResumeRules.wait(for: quota, of: "claude-code", at: now)
  }

  @Test("Every spent window of the account is waited for, the last to come back, and a while more")
  func accountWindows() throws {
    let wait = try #require(
      wait(
        quota(
          window("session", .session, in: 600), window("week", .weekly, in: 7_200),
          window("opus", .weeklyModel("Opus"), in: 90_000))))
    #expect(wait.windowIDs == ["session", "week"])
    #expect(wait.resetsAt == now.addingTimeInterval(7_200))
    #expect(wait.resumesAt == wait.resetsAt.addingTimeInterval(QuotaResumeRules.margin))
  }

  @Test("A model's window alone is waited for, the first to come back")
  func modelWindows() {
    let wait = wait(
      quota(
        window("session", .session, used: 0.4, in: 600),
        window("opus", .weeklyModel("Opus"), in: 90_000),
        window("fable", .weeklyModel("Fable"), in: 9_000)))
    #expect(wait?.windowIDs == ["fable"])
  }

  @Test("The refusal's own words say what is waited for, when they say a reset")
  func saidByTheRefusal() throws {
    func date(_ text: String) throws -> Date {
      try #require(ISO8601DateFormatter().date(from: text))
    }
    func wait(_ text: String, at refusedAt: Date) -> QuotaWait? {
      QuotaResumeRules.wait(
        saidBy: ConversationEntry(id: "e", date: refusedAt, content: .notice(.error(text))),
        of: "claude-code", at: refusedAt.addingTimeInterval(2))
    }
    let refusedAt = try date("2026-12-22T18:04:18Z")
    let session = try #require(
      wait("You've hit your 5-hour limit · resets 8:40pm (Europe/Paris)", at: refusedAt))
    #expect(session.resetsAt == (try date("2026-12-22T19:40:00Z")))
    #expect(session.resumesAt == session.resetsAt.addingTimeInterval(QuotaResumeRules.margin))
    #expect(session.windowIDs.isEmpty)
    let week = wait(
      "You've hit your weekly limit · resets Dec 26 at 4am (Europe/Paris)", at: refusedAt)
    #expect(week?.resetsAt == (try date("2026-12-26T03:00:00Z")))
    // Past midnight, and refused as the limit lifts.
    let night = wait("You've hit your 5-hour limit · resets 1:40am (Europe/Paris)", at: refusedAt)
    #expect(night?.resetsAt == (try date("2026-12-23T00:40:00Z")))
    let late = wait(
      "You've hit your 5-hour limit · resets 8:40pm (Europe/Paris)",
      at: try date("2026-12-22T19:40:20Z"))
    #expect(late?.resetsAt == (try date("2026-12-22T19:40:00Z")))
    // Not at once: three tries in a row would be spent before the limit lifts.
    #expect(late?.resumesAt == (try date("2026-12-22T19:43:20Z")))
    // Refused past midnight, and past the new year, for a reset just before.
    let midnight = wait(
      "You've hit your 5-hour limit · resets 11:59pm (Europe/Paris)",
      at: try date("2026-12-22T23:01:00Z"))
    #expect(midnight?.resetsAt == (try date("2026-12-22T22:59:00Z")))
    let year = wait(
      "You've hit your weekly limit · resets Dec 31 at 11:59pm (Europe/Paris)",
      at: try date("2026-12-31T23:01:00Z"))
    #expect(year?.resetsAt == (try date("2026-12-31T22:59:00Z")))
    // Yesterday's refusal is not what ended today's turn.
    let old = ConversationEntry(
      id: "e", date: refusedAt,
      content: .notice(.error("You've hit your 5-hour limit · resets 8:40pm (Europe/Paris)")))
    #expect(
      QuotaResumeRules.wait(
        saidBy: old, of: "claude-code", at: refusedAt.addingTimeInterval(86_400)) == nil)
    #expect(wait("You've hit your limit", at: refusedAt) == nil)
    #expect(QuotaResumeRules.wait(saidBy: nil, of: "claude-code", at: refusedAt) == nil)
  }

  @Test("Nothing is waited for without a spent window, or without knowing when it is back")
  func nothing() {
    #expect(wait(nil) == nil)
    #expect(wait(quota(window("session", .session, used: 0.9, in: 600))) == nil)
    #expect(wait(quota(window("session", .session, in: -600))) == nil)
    #expect(wait(quota(window("session", .session, in: nil))) == nil)
    #expect(
      wait(quota(window("session", .session, in: 600), window("week", .weekly, in: nil))) == nil)
  }

  @Test("Back once its windows and the account's are, whatever another model's says")
  func isBack() throws {
    let wait = try #require(wait(quota(window("session", .session, in: 600))))
    let later = now.addingTimeInterval(900)
    func isBack(_ windows: QuotaWindow...) -> Bool {
      QuotaResumeRules.isBack(
        wait, in: AccountQuota(windows: windows, measuredAt: later), at: later)
    }
    #expect(isBack(window("session", .session, used: 0, in: 18_000)))
    #expect(!isBack(window("session", .session, in: 18_000)))
    #expect(
      !isBack(window("session", .session, used: 0, in: 18_000), window("week", .weekly, in: 90_000))
    )
    #expect(
      isBack(
        window("session", .session, used: 0, in: 18_000),
        window("opus", .weeklyModel("Opus"), in: 90_000)))
  }

  @Test("A conversation is read for a limit only near one")
  func mayBeLimited() {
    #expect(!QuotaResumeRules.mayBeLimited(nil, at: now))
    #expect(
      !QuotaResumeRules.mayBeLimited(quota(window("w", .weekly, used: 0.5, in: 60)), at: now))
    #expect(QuotaResumeRules.mayBeLimited(quota(window("w", .weekly, used: 0.8, in: 60)), at: now))
  }

  @Test("A command of the CLI after the refusal is no turn, unless it moves the conversation on")
  func commandsAfterTheRefusal() {
    func ends(_ contents: ConversationEntry.Content...) -> Bool {
      QuotaResumeRules.endsOnRefusal(
        contents.enumerated().map { ConversationEntry(id: "\($0.offset)", content: $0.element) })
    }
    let refusal = ConversationEntry.Content.notice(.error("You've hit your limit"))
    #expect(ends(refusal))
    #expect(ends(refusal, .notice(.command("/usage")), .notice(.information("41%"))))
    #expect(!ends(refusal, .notice(.command("/clear"))))
    #expect(!ends(refusal, .userPrompt("go", attachments: [])))
    #expect(!ends())
  }

  @Test("A draft in Codex's prompt is seen, its greyed hint left out of the screen")
  func unframedPrompt() {
    func holds(_ screen: String) -> Bool? {
      PromptInputRecognition.unframedPromptHoldsText(undimmedScreen: screen)
    }
    #expect(holds("› an old message\n\nanswer\n\n› \n  gpt-5 · 40% left") == false)
    #expect(holds("› an old message\n\nanswer\n\n› and then\n  gpt-5") == true)
    #expect(holds("no prompt") == nil)
  }

  @Test("What the session is told is the application's message, not the user's")
  func message() throws {
    let relayed = try #require(RelayedMessage(QuotaResumeRules.message))
    #expect(relayed.sender == .application)
    #expect(relayed.body.hasPrefix("The account's usage limit has lifted."))
    #expect(CoordinatorInstructions.userText(of: QuotaResumeRules.message) == nil)
    #expect(RelayedMessage("[Polyvibe] some other words") == nil)
  }
}
