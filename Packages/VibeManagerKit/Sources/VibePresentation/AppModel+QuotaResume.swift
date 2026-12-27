import Foundation
import VibeApplication
import VibeDomain

/// A session stopped at its account's limit goes on by itself once the quota is back (#681), when
/// no account of the backup chain took it (#600): told so in its prompt, as the user would.
///
/// The quota is asked again before anything is typed, and nothing is typed over a draft, a panel
/// or a question: the session is tried again later. A turn that starts — the user's, its
/// coordinator's, the CLI going on by itself — ends the wait, and one the application did not see
/// is told by the conversation, which no longer ends on the refusal.
extension AppModel {
  /// Whether a session of the account can wait for its quota at all.
  func canWaitForQuota(of providerID: String) -> Bool {
    guard quotaResume.isEnabled, let quotas = usage?.quotas else { return false }
    return quotas.isTrackingEnabled() && quotas.isAccount(providerID)
  }

  /// Whether a turn that just ended may have stopped at the account's limit: its conversation is
  /// read only then. The account is asked again when its last reading is old; one that cannot be
  /// read now says nothing, and the conversation tells.
  func mayBeLimited(_ providerID: String) async -> Bool {
    let recent = clock.now().addingTimeInterval(-QuotaResumeRules.readingAge)
    var entry = usage?.quotas.entry(for: providerID)
    let isUnread: Bool =
      switch entry?.reading {
      case .unavailable(.failed), .unavailable(.temporarilyUnavailable),
        .unavailable(.unrecognized), nil:
        true
      case .measured, .unavailable: false
      }
    if isUnread || entry.map({ $0.readAt < recent }) ?? true {
      entry = await quotaReading(of: providerID, since: recent, isUrgent: false)
    }
    return isUnreadForNow(entry, since: recent)
      || QuotaResumeRules.mayBeLimited(entry?.reading.quota, at: clock.now())
  }

  /// Whether the account, asked since `date`, did not give its figures though it has some: its
  /// CLI failed, or its provider refused. Signed out, or not asked at all, is another matter.
  private func isUnreadForNow(_ entry: AccountQuotaService.Entry?, since date: Date) -> Bool {
    guard let entry else { return false }
    switch entry.reading {
    case .unavailable(.failed), .unavailable(.temporarilyUnavailable),
      .unavailable(.unrecognized):
      return true
    // Figures kept from before.
    case .measured: return entry.readAt < date
    case .unavailable: return false
    }
  }

  /// The session stopped at its account's limit: it waits for the quota, when its end is known.
  /// - Parameters:
  ///   - turn: the session's turns when the one refused ended: one more, and it moved on.
  ///   - refusal: what the conversation ends on. The reset it says is taken at its word, and the
  ///     account only asked once it has come.
  func waitForQuota(
    _ id: SessionID, of providerID: String, since date: Date, turn: Int? = nil,
    refusal: ConversationEntry? = nil
  ) async {
    diagnostics.record(
      .session, .debug, "session.limitReached",
      [
        "session": diagnostics.pseudonym(id),
        "agent": .token(AgentProviderID(providerID).diagnosticToken),
        "said": .flag(refusal != nil),
      ])
    // Refused long after it was resumed, it worked meanwhile.
    if let resumed = quotaResume.resumes[id],
      date.timeIntervalSince(resumed.date) > QuotaResumeRules.refusalDelay
    {
      quotaResume.resumes[id] = nil
    }
    guard canWaitForQuota(of: providerID), isStoppedAtLimit(id, of: providerID),
      quotaResume.resumes[id].map({ $0.count < QuotaResumeRules.maximumAttempts }) ?? true
    else { return }
    var wait = QuotaResumeRules.wait(saidBy: refusal, of: providerID, at: date)
    if wait == nil {
      let entry = await readingAtRefusal(of: id, providerID, since: date, turn: turn)
      wait = QuotaResumeRules.wait(for: entry?.reading.quota, of: providerID, at: clock.now())
    }
    guard quotaResume.isEnabled, isStoppedAtLimit(id, of: providerID), quotaResume.turns[id] == turn
    else { return }
    guard let wait else {
      diagnostics.record(
        .session, .notice, "session.quotaWaitUnknown", ["session": diagnostics.pseudonym(id)])
      return
    }
    diagnostics.record(
      .session, .info, "session.quotaWait", ["session": diagnostics.pseudonym(id)])
    setQuotaWait(wait, for: id)
    startQuotaResumeTicker()
  }

  private func isStoppedAtLimit(_ id: SessionID, of providerID: String) -> Bool {
    launcher?.isRunning(id) == true && mayGoOn(id, with: providerID)
  }

  /// Whether the session is still the one that waits, its agent running or not.
  private func mayGoOn(_ id: SessionID, with providerID: String) -> Bool {
    guard let session = sessions.first(where: { $0.id == id }) else { return false }
    return session.status != .archived && session.agent?.providerID == providerID
      && activity(for: id)?.isPromptAtWorkPastNotices != true
  }

  /// The account's quota after the refusal, asked again while it fails: nothing else would tell
  /// what to wait for. Given up when the session moves on.
  private func readingAtRefusal(
    of id: SessionID, _ providerID: String, since date: Date, turn: Int?
  ) async -> AccountQuotaService.Entry? {
    for attempt in 0..<3 {
      if attempt > 0 { try? await Task.sleep(for: quotaResume.readingRetryDelay) }
      guard quotaResume.turns[id] == turn, canWaitForQuota(of: providerID) else { return nil }
      // A failure keeps the figures of before: neither they nor it say anything of now.
      guard let entry = await quotaReading(of: providerID, since: date), entry.readAt >= date
      else { continue }
      switch entry.reading {
      case .unavailable(.failed), .unavailable(.temporarilyUnavailable),
        .unavailable(.unrecognized):
        continue
      case .measured, .unavailable: return entry
      }
    }
    return nil
  }

  /// The conversation's Cancel, and whatever moves the session on.
  func forgetQuotaWait(_ id: SessionID) {
    guard quotaResume.waits[id] != nil else { return }
    setQuotaWait(nil, for: id)
  }

  func setQuotaWait(_ wait: QuotaWait?, for id: SessionID) {
    quotaResume.setWait(wait, for: id)
    conversations.existingModel(for: id)?.quotaResumesAt = wait?.resumesAt
  }

  /// Reads the waits kept, once the agents left running are adopted.
  func startQuotaResume() async {
    quotaResume.disabled = { [weak self] in self?.forgetEveryQuotaWait() }
    await quotaResume.load()
    guard quotaResume.isEnabled else { return forgetEveryQuotaWait() }
    for (id, wait) in quotaResume.waits {
      conversations.existingModel(for: id)?.quotaResumesAt = wait.resumesAt
    }
    startQuotaResumeTicker()
  }

  private func forgetEveryQuotaWait() {
    for id in quotaResume.waits.keys { forgetQuotaWait(id) }
  }

  /// Looks at what is due until nothing waits: a minute at most between two looks, so that a Mac
  /// that slept past a reset resumes soon after it wakes.
  func startQuotaResumeTicker() {
    guard quotaResume.ticker == nil, !quotaResume.waits.isEmpty else { return }
    quotaResume.ticker = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        await self.resumeDueSessions()
        guard
          let next = self.quotaResume.waits.keys.compactMap(self.quotaResume.dueDate).min()
        else {
          self.quotaResume.ticker = nil
          return
        }
        let delay = min(max(next.timeIntervalSince(self.clock.now()), 1), 60)
        try? await Task.sleep(for: .seconds(delay))
      }
    }
  }

  /// One session at a time, in the order they come due.
  func resumeDueSessions() async {
    let now = clock.now()
    let due = quotaResume.waits.filter { quotaResume.dueDate(of: $0.key) ?? now <= now }
      .sorted { $0.value.resumesAt < $1.value.resumesAt }
    for (id, wait) in due where quotaResume.waits[id] == wait {
      await resumeIfQuotaIsBack(id, wait)
    }
  }

  private func resumeIfQuotaIsBack(_ id: SessionID, _ wait: QuotaWait) async {
    let firstTry = quotaResume.firstTries[id] ?? clock.now()
    quotaResume.firstTries[id] = firstTry
    guard mayGoOn(id, with: wait.providerID),
      clock.now().timeIntervalSince(firstTry) < QuotaResumeRules.patience
    else { return forgetQuotaWait(id) }
    // Not running yet: a restoration the user has still to accept, a restart under way. Nor is an
    // agent that has not drawn its prompt written to.
    // Claude Code's menu of the limit takes the prompt's place, and stays until it is answered:
    // it is closed once the quota is back, rather than waited on.
    let showsLimitMenu = await showsLimitMenu(id)
    // A turn a notice opened, which the CLI runs after all: nothing is typed over it (#779).
    if !showsLimitMenu, activity(for: id)?.isTurnUnprompted == true,
      let screens = await launcher?.screens(of: id),
      AgentPanelRecognition.showsTurnUnderWay(screen: screens.shown)
    {
      return postpone(wait, of: id, by: QuotaResumeRules.busyDelay)
    }
    if !showsLimitMenu, await launcher?.showsPrompt(of: id) != true {
      return postpone(wait, of: id, by: QuotaResumeRules.busyDelay)
    }
    // Before the quota is asked: a draft left for hours costs nothing more than this look.
    if let block = await typingBlock(of: id, overQuotaNotice: true),
      !(showsLimitMenu && block == .panel)
    {
      return postpone(wait, of: id, by: QuotaResumeRules.busyDelay)
    }
    switch await stillEndsOnRefusal(id) {
    case true?: break
    case false?: return forgetQuotaWait(id)
    case nil: return postpone(wait, of: id, by: QuotaResumeRules.busyDelay)
    }
    let entry = await quotaReading(of: wait.providerID, since: wait.resumesAt)
    // Cancelled, or gone on, meanwhile.
    guard quotaResume.waits[id] == wait else { return }
    let now = clock.now()
    if let entry, entry.readAt >= wait.resumesAt, let quota = entry.reading.quota {
      guard QuotaResumeRules.isBack(wait, in: quota, at: now) else {
        if let next = QuotaResumeRules.wait(for: quota, of: wait.providerID, at: now) {
          return setQuotaWait(next, for: id)
        }
        return postpone(wait, of: id, by: QuotaResumeRules.unknownResetDelay)
      }
    } else if !wait.windowIDs.isEmpty || !isUnreadForNow(entry, since: wait.resumesAt) {
      return postpone(wait, of: id, by: QuotaResumeRules.failedReadingDelay)
    }
    // Not read, the reset the refusal said is past: a session refused again waits again.
    if showsLimitMenu { return await dismissLimitMenu(of: id, wait) }
    // A key typed since in a prompt that cannot be read may be a draft: the session is the user's.
    if await mayHoldUnreadDraft(id) { return forgetQuotaWait(id) }
    guard quotaResume.waits[id] == wait else { return }
    // Counted before: a turn refused at once may end while Return is still being watched.
    let before = quotaResume.resumes[id]
    quotaResume.resumes[id] = ((before?.count ?? 0) + 1, now)
    let outcome = await typeCoordinationMessageReporting(
      QuotaResumeRules.message, into: id, overQuotaNotice: true)
    if case .notTyped = outcome {
      quotaResume.resumes[id] = before
      guard quotaResume.waits[id] == wait else { return }
      return postpone(wait, of: id, by: QuotaResumeRules.busyDelay)
    }
    diagnostics.record(
      .session, .info, "session.quotaResumed", ["session": diagnostics.pseudonym(id)])
    if quotaResume.waits[id] == wait { forgetQuotaWait(id) }
    // A message the agent did not take is given Return again (#435).
    if coordination.leftInInput[id] != nil { startCoordinationTicker() }
  }

  private func showsLimitMenu(_ id: SessionID) async -> Bool {
    guard let screens = await launcher?.screens(of: id) else { return false }
    return AgentPanelRecognition.showsLimitMenu(screen: screens.shown)
  }

  /// Closes the menu Claude Code left over its prompt at the limit, the quota back: Escape, as
  /// its "Stop and wait for limit to reset". The session is tried again a while later — the CLI
  /// may go on by itself meanwhile, which ends the wait; else it is told to, its prompt back.
  /// Nothing is pressed over anything else: the screen is read again, as is what holds the keys.
  private func dismissLimitMenu(of id: SessionID, _ wait: QuotaWait) async {
    let dismissals = quotaResume.menuDismissals[id] ?? 0
    guard dismissals < QuotaResumeRules.maximumMenuDismissals else { return forgetQuotaWait(id) }
    guard await typingBlock(of: id, overQuotaNotice: true) == .panel, await showsLimitMenu(id),
      quotaResume.waits[id] == wait, await launcher?.writeAnswer(TerminalKeys.escape, to: id) == true
    else { return postpone(wait, of: id, by: QuotaResumeRules.busyDelay) }
    quotaResume.menuDismissals[id] = dismissals + 1
    diagnostics.record(
      .session, .info, "session.quotaMenuDismissed", ["session": diagnostics.pseudonym(id)])
    postpone(wait, of: id, by: QuotaResumeRules.menuDelay)
  }

  private func postpone(_ wait: QuotaWait, of id: SessionID, by delay: TimeInterval) {
    guard quotaResume.waits[id] == wait else { return }
    quotaResume.retries[id] = clock.now().addingTimeInterval(delay)
  }

  /// Whether nothing came after the refusal: a turn taken while the application was closed, or
  /// another conversation, is not to be told to go on. `nil` when the conversation cannot be read.
  private func stillEndsOnRefusal(_ id: SessionID) async -> Bool? {
    if waitsOnQuotaNoticeOnly(id) { return true }
    guard let session = sessions.first(where: { $0.id == id }) else { return false }
    return await conversations.entries(of: session).map(QuotaResumeRules.endsOnRefusal)
  }

  private func mayHoldUnreadDraft(_ id: SessionID) async -> Bool {
    guard let typed = pane(for: id)?.lastKeyboardInputAt, let since = quotaResume.since[id],
      typed > since
    else { return false }
    guard let screens = await launcher?.screens(of: id) else { return true }
    return PromptInputRecognition.input(screen: screens.undimmed) == nil
      && PromptInputRecognition.unframedPromptHoldsText(undimmedScreen: screens.undimmed) == nil
  }

  /// Whether all the session waits on is what its CLI says of the quota — Antigravity's refusal,
  /// Claude Code's “press enter to continue” after a reset it slept through: no dialog holds the
  /// prompt.
  func waitsOnQuotaNoticeOnly(_ id: SessionID) -> Bool {
    let requests = activity(for: id)?.requests ?? []
    return !requests.isEmpty
      && requests.allSatisfy { request in
        guard case .inTerminal(let prompt) = request.content else { return false }
        return prompt.reportsQuotaExhausted || prompt.reportsQuotaBack
      }
  }
}
