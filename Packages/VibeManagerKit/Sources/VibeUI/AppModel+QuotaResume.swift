import Foundation
import VibeApplication
import VibeDomain

/// A session stopped at its account's limit goes on by itself once the quota is back (#681), when
/// no account of the backup chain took it (#600): told so in its prompt, as the user would.
///
/// The quota is asked again before anything is typed, and nothing is typed over a draft, a panel
/// or a question: the session is tried again later. A turn that starts — the user's, its
/// coordinator's, the CLI going on by itself — ends the wait.
extension AppModel {
  /// Whether a turn of the session that just ended is worth looking into.
  func mayWaitForQuota(of providerID: String) -> Bool {
    guard quotaResume.isEnabled, let quotas = usage?.quotas, quotas.isAccount(providerID) else {
      return false
    }
    return QuotaResumeRules.mayBeLimited(quotas.entry(for: providerID), at: clock.now())
  }

  /// The session stopped at its account's limit: it waits for the quota, when its end is known.
  func waitForQuota(_ id: SessionID, of providerID: String, since date: Date) async {
    guard quotaResume.isEnabled, isStoppedAtLimit(id, of: providerID),
      quotaResume.attempts[id, default: 0] < QuotaResumeRules.maximumAttempts,
      let entry = await quotaReading(of: providerID, since: date), entry.readAt >= date,
      let wait = QuotaResumeRules.wait(
        for: entry.reading.quota, of: providerID, at: clock.now()),
      quotaResume.isEnabled, isStoppedAtLimit(id, of: providerID)
    else { return }
    diagnostics.record(
      .session, .info, "session.quotaWait", ["session": diagnostics.pseudonym(id)])
    setQuotaWait(wait, for: id)
    startQuotaResumeTicker()
  }

  private func isStoppedAtLimit(_ id: SessionID, of providerID: String) -> Bool {
    guard let session = sessions.first(where: { $0.id == id }) else { return false }
    return session.status != .archived && session.agent?.providerID == providerID
      && launcher?.isRunning(id) == true && activity(for: id)?.promptActivity != .working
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
        guard let next = self.quotaResume.waits.values.map(\.resumesAt).min() else {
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
    let due = quotaResume.waits.filter { $0.value.resumesAt <= now }
      .sorted { $0.value.resumesAt < $1.value.resumesAt }
    for (id, wait) in due where quotaResume.waits[id] == wait {
      await resumeIfQuotaIsBack(id, wait)
    }
  }

  private func resumeIfQuotaIsBack(_ id: SessionID, _ wait: QuotaWait) async {
    guard isStoppedAtLimit(id, of: wait.providerID),
      clock.now().timeIntervalSince(wait.resetsAt) < QuotaResumeRules.patience
    else { return forgetQuotaWait(id) }
    let entry = await quotaReading(of: wait.providerID, since: wait.resumesAt)
    // Cancelled, or gone on, while the quota was asked.
    guard quotaResume.waits[id] == wait else { return }
    guard let entry, entry.readAt >= wait.resumesAt, let quota = entry.reading.quota else {
      return postpone(wait, of: id, by: QuotaResumeRules.failedReadingDelay)
    }
    let now = clock.now()
    guard QuotaResumeRules.isBack(wait, in: quota, at: now) else {
      if let next = QuotaResumeRules.wait(for: quota, of: wait.providerID, at: now) {
        return setQuotaWait(next, for: id)
      }
      return postpone(wait, of: id, by: QuotaResumeRules.unknownResetDelay)
    }
    // Counted before: a turn refused at once may end while Return is still being watched.
    let attempts = quotaResume.attempts[id, default: 0]
    quotaResume.attempts[id] = attempts + 1
    let outcome = await typeCoordinationMessageReporting(
      QuotaResumeRules.message, into: id, overQuotaNotice: true)
    if case .notTyped = outcome {
      quotaResume.attempts[id] = attempts
      guard quotaResume.waits[id] == wait else { return }
      return postpone(wait, of: id, by: QuotaResumeRules.busyDelay)
    }
    diagnostics.record(
      .session, .info, "session.quotaResumed", ["session": diagnostics.pseudonym(id)])
    if quotaResume.waits[id] == wait { forgetQuotaWait(id) }
    // A message the agent did not take is given Return again (#435).
    if coordination.leftInInput[id] != nil { startCoordinationTicker() }
  }

  private func postpone(_ wait: QuotaWait, of id: SessionID, by delay: TimeInterval) {
    var later = wait
    later.resumesAt = clock.now().addingTimeInterval(delay)
    setQuotaWait(later, for: id)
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
