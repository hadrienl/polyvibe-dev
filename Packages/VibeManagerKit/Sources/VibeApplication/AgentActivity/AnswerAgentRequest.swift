import Foundation
import VibeDomain

/// Answers a request of an agent from outside its terminal (#40), by typing into that terminal
/// exactly what the user would.
///
/// No other way to the agent exists: no hook that decides, no API. What the terminal shows stays
/// true, and the answer reads in it afterwards as if it had been typed. The keys go to the
/// terminal of the request's own session, looked up when they are written — the session in front
/// of the user is never touched.
public struct AnswerAgentRequest: Sendable {
  public struct Failure: Sendable {
    public let requestID: String
    public let outcome: Outcome
    public let request: String
    public let answer: String
    public let before: String
    public let after: String
    public let keys: [[UInt8]]
    public let writtenKeys: [[UInt8]]

    public init(
      requestID: String, outcome: Outcome, request: String, answer: String,
      before: String, after: String, keys: [[UInt8]], writtenKeys: [[UInt8]]
    ) {
      self.requestID = requestID
      self.outcome = outcome
      self.request = request
      self.answer = answer
      self.before = before
      self.after = after
      self.keys = keys
      self.writtenKeys = writtenKeys
    }
  }
  public enum Outcome: String, Hashable, Sendable, DiagnosticTokenConvertible {
    case sent
    /// The request is no longer the one on screen: answered, refused or gone meanwhile.
    case requestGone
    /// The request is there, but this answer cannot be given to it from outside.
    case notAnswerable
    /// The session has no running terminal to type into.
    case terminalUnavailable
    /// The request went away between two keystrokes of a longer answer, or its dialog did not move
    /// on to what the next one answers: the rest was not typed.
    case interrupted
    /// The dialog drawn in the terminal does not offer this answer, or could not be read: nothing
    /// was typed (#273).
    case notOnScreen
    /// The dialog drawn in the terminal is not known to be the request's: it shows another's, or
    /// one more request's, or cannot be read whole. Nothing was typed (#283).
    case otherDialog
  }

  /// How long a terminal must stay silent before the next keystroke, and how long it is waited for
  /// at most: an interface redraws after each key, and the next one must reach the redrawn dialog.
  public static let quietPeriod: Duration = .milliseconds(80)
  public static let settleLimit: Duration = .seconds(1)

  private let tracker: TrackAgentActivity
  private let write: @Sendable (SessionID, [UInt8]) async -> Bool
  private let lastOutput: @Sendable (SessionID) async -> ContinuousClock.Instant?
  private let screen: @Sendable (SessionID) async -> String?
  private let redraw: @Sendable (SessionID) async -> Bool
  private let enlarge: @Sendable (SessionID, Int) async -> Bool
  private let restore: @Sendable (SessionID) async -> Void
  private let sleep: @Sendable (Duration) async throws -> Void
  private let diagnostics: Diagnostics
  private let confirmsDelivery: Bool
  private let unreadKeyLimit: Duration
  private let failed: @Sendable (Failure) async -> Void

  /// - Parameters:
  ///   - write: types bytes into the session's running terminal; `false` when none runs.
  ///   - lastOutput: when the session's terminal last wrote something.
  ///   - screen: what the session's terminal shows now, as text; `nil` when it cannot be told.
  ///   - redraw: has the session's agent draw its whole screen again, when what `screen` reads
  ///     cannot be all of it — its history trimmed (#563); `false` when nothing was asked.
  ///   - enlarge: gives the session's terminal that many rows, for a dialog too tall for it to be
  ///     drawn whole (#915); `false` when it was not, and `restore` is then not called.
  ///   - restore: gives it back the size it had.
  public init(
    tracker: TrackAgentActivity,
    write: @escaping @Sendable (SessionID, [UInt8]) async -> Bool,
    lastOutput: @escaping @Sendable (SessionID) async -> ContinuousClock.Instant? = { _ in nil },
    screen: @escaping @Sendable (SessionID) async -> String? = { _ in nil },
    redraw: @escaping @Sendable (SessionID) async -> Bool = { _ in false },
    enlarge: @escaping @Sendable (SessionID, Int) async -> Bool = { _, _ in false },
    restore: @escaping @Sendable (SessionID) async -> Void = { _ in },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    diagnostics: Diagnostics = .disabled,
    confirmsDelivery: Bool = false,
    unreadKeyLimit: Duration = AnswerAgentRequest.unreadKeyLimit,
    failed: @escaping @Sendable (Failure) async -> Void = { _ in }
  ) {
    self.tracker = tracker
    self.write = write
    self.lastOutput = lastOutput
    self.screen = screen
    self.redraw = redraw
    self.enlarge = enlarge
    self.restore = restore
    self.sleep = sleep
    self.diagnostics = diagnostics
    self.confirmsDelivery = confirmsDelivery
    self.unreadKeyLimit = unreadKeyLimit
    self.failed = failed
  }

  @discardableResult
  public func callAsFunction(_ answer: AgentAnswer, to id: AgentRequestID) async -> Outcome {
    let request = await tracker.state(for: id.sessionID)?.requests.first { $0.id == id }
    var before = await screen(id.sessionID)
    var keys =
      await tracker.keystrokes(
        for: answer, to: id, screen: await tracker.dialogScreen(before, in: id.sessionID)) ?? []
    var written: [[UInt8]] = []
    var reread: String?
    var isEnlarged = false
    let outcome = await give(
      answer, to: id, written: &written, reread: &reread, isEnlarged: &isEnlarged)
    // Read before the terminal is given its size back: what the answer was refused on.
    var seen: AgentDialogSeen?
    if outcome == .otherDialog {
      seen = await tracker.dialogSeen(await screen(id.sessionID), insteadOf: id)
    }
    if isEnlarged { await restore(id.sessionID) }
    // Read again before anything was typed: the report shows what the keys were read off.
    if let reread {
      before = reread
      keys =
        await tracker.keystrokes(
          for: answer, to: id, screen: await tracker.dialogScreen(reread, in: id.sessionID)) ?? []
    }
    if [.notOnScreen, .otherDialog, .interrupted].contains(outcome), let request {
      await failed(
        Failure(
          requestID: String(describing: id), outcome: outcome,
          request: String(reflecting: request.content), answer: answer.reported,
          before: answer.withoutTypedText(before ?? "<unavailable>"),
          after: answer.withoutTypedText(await screen(id.sessionID) ?? "<unavailable>"),
          keys: keys, writtenKeys: written))
    }
    var fields: [(name: StaticString, value: DiagnosticValue)] = [
      ("session", diagnostics.pseudonym(id.sessionID)),
      ("outcome", .token(DiagnosticToken(outcome))), ("answer", .token(answer.diagnosticToken)),
    ]
    if let seen { fields.append(("dialog", .token(DiagnosticToken(seen)))) }
    if isEnlarged { fields.append(("enlarged", .flag(true))) }
    diagnostics.log.record(
      DiagnosticEvent(
        .session, outcome == .sent ? .info : .notice, "request.answered", fields: fields))
    return outcome
  }

  private func give(
    _ answer: AgentAnswer, to id: AgentRequestID, written: inout [[UInt8]],
    reread: inout String?, isEnlarged: inout Bool
  ) async -> Outcome {
    guard await tracker.offers(answer, to: id) else {
      return await tracker.isFirstRequest(id) ? .notAnswerable : .requestGone
    }
    if let request = await tracker.state(for: id.sessionID)?.requests.first,
      request.id == id, request.isAsynchronous,
      request.reference.tool == "request_user_input_async"
    {
      return await giveCodexQuestion(answer, request: request, written: &written)
    }
    let read = await readScreen(answering: answer, to: id)
    if read.isReread { reread = read.text }
    var text = read.text
    var isReread = read.isReread
    // Too tall for its terminal, the dialog is drawn cut short, and would be at every try: it is
    // read, and answered, in a terminal tall enough for it.
    if let lines = await tracker.linesOfCutDialog(text, in: id.sessionID),
      lines <= Self.tallestDialog
    {
      isEnlarged = await enlarge(id.sessionID, Self.rows(forDialogOf: lines))
      if isEnlarged, let whole = await readWholeDialog(in: id.sessionID) {
        text = whole
        reread = whole
        isReread = true
      }
    }
    // Whose dialog is drawn is read off the screen, against every request the agent reported
    // before drawing it (#283). The screen is read first: every dialog on it was reported by then,
    // and once the log is read up to its end, every report is known. Read again after, it must
    // show the same dialog — the keys are taken from that last reading.
    let isNamedOnScreen = await tracker.readsRequestsOnScreen(id.sessionID)
    if isNamedOnScreen {
      let before = text
      guard await tracker.catchUp(id.sessionID), let before else {
        return await tracker.isFirstRequest(id) ? .otherDialog : .requestGone
      }
      text = await screen(id.sessionID)
      if isReread { reread = text }
      guard let text, await tracker.dialogOnScreen(text, readBefore: before, isFor: id) else {
        // Another request's, drawn before this one: its card takes this one's place.
        if let text,
          await tracker.nameDialogOnScreen(text, readBefore: before, in: id.sessionID),
          await !tracker.isFirstRequest(id)
        {
          return .requestGone
        }
        let isFirst = await tracker.isFirstRequest(id)
        // A dialog no hook reports may be the one drawn: its card takes this one's place, to be
        // answered from there (#603).
        if let text,
          await tracker.dialogUnreportedOnScreen(text, readBefore: before, in: id.sessionID)
        {
          return .requestGone
        }
        return isFirst ? .otherDialog : .requestGone
      }
    }
    // Which key takes the answer is read off the dialog as drawn now (#273).
    let drawn = await tracker.dialogScreen(text, in: id.sessionID)
    guard let steps = await tracker.keystrokes(for: answer, to: id, screen: drawn),
      !steps.isEmpty
    else {
      return await tracker.isFirstRequest(id) ? .notOnScreen : .requestGone
    }
    var finalScreen = text
    var typed = ContinuousClock.now
    for (index, step) in steps.enumerated() {
      if index > 0 {
        await settle(id.sessionID)
        // Whatever the agent said meanwhile may have taken the dialog away: the next key would
        // then land in its prompt.
        guard await tracker.isFirstRequest(id) else { return .interrupted }
        // A key the dialog has not taken yet, or has taken otherwise: the rest is not typed, and
        // the request still waits — never shown answered while the terminal asks on.
        if await tracker.rereadsScreen(beforeStep: index, of: answer, for: id),
          await !screenAsks(Array(steps[index...]), of: answer, to: id)
        {
          return .interrupted
        }
      }
      if index == 0, isNamedOnScreen {
        // Read once more, right before the key: answered in the terminal meanwhile, the dialog has
        // left its place to another.
        finalScreen = await screen(id.sessionID)
        guard let shown = await tracker.drawnDialog(finalScreen, in: id.sessionID),
          await tracker.drawnDialog(text, in: id.sessionID) == shown,
          await tracker.isFirstRequest(id)
        else { return await tracker.isFirstRequest(id) ? .otherDialog : .requestGone }
        typed = ContinuousClock.now
      } else if confirmsDelivery, index == steps.count - 1 {
        // Earlier answers may already have advanced to a review. Only leaving the
        // dialog that awaits the final key proves the whole interaction completed.
        finalScreen = await screen(id.sessionID)
        // Before the write: what the agent draws after it, however quick, answers the key.
        typed = ContinuousClock.now
      }
      guard await write(id.sessionID, step) else { return .terminalUnavailable }
      written.append(step)
    }
    if confirmsDelivery {
      let original = await tracker.dialogScreen(finalScreen, in: id.sessionID)
      // Counted from the agent's first redraw after the last key: an agent too busy to read its
      // input, on a loaded Mac, read that key more than fifteen seconds late, and the same answer
      // given again from its card left its digit in the prompt (#653).
      var firstRedraw: ContinuousClock.Instant?
      var outputRead: ContinuousClock.Instant?
      var changedReadings = 0
      while await tracker.isFirstRequest(id) {
        await settle(id.sessionID)
        var reading: String?
        if firstRedraw == nil, let finalScreen, let output = await lastOutput(id.sessionID) {
          // Nothing drawn since the key, or nothing that changed the screen typed into — output
          // read late, or drawn before it: the key is still unread. The screen is read again only
          // once the terminal has written something new.
          if output >= typed, output != outputRead {
            outputRead = output
            reading = await screen(id.sessionID)
            if let reading, reading != finalScreen { firstRedraw = ContinuousClock.now }
          }
          if firstRedraw == nil {
            guard ContinuousClock.now - typed < unreadKeyLimit, !Task.isCancelled else {
              return .interrupted
            }
            continue
          }
        }
        let since = firstRedraw ?? typed
        if reading == nil { reading = await screen(id.sessionID) }
        if let current = reading {
          let dialog = await tracker.dialogScreen(current, in: id.sessionID)
          let changed =
            original == nil
            ? finalScreen.map { current != $0 } ?? false
            : (dialog?.options != original?.options
              || dialog?.confirmation?.server != original?.confirmation?.server
              || dialog?.confirmation?.message != original?.confirmation?.message
              || dialog?.folderTrust?.folder != original?.folderTrust?.folder
              || Self.importsChanged(dialog?.externalImports, from: original?.externalImports))
          changedReadings =
            changed && !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? changedReadings + 1 : 0
          if changedReadings >= 2 { break }
        }
        guard ContinuousClock.now - since < Self.confirmationLimit,
          !Task.isCancelled
        else {
          return .interrupted
        }
      }
    }
    await tracker.answerSent(id)
    return .sent
  }

  /// An asynchronous Codex question waits behind the prompt, opened with Shift+Left, and is
  /// answered on its own: a choice by the arrows, words by a paste, which Codex puts in its
  /// "Other" field (`tui/src/bottom_pane/async_questions/input.rs`, 0.179). Opened from here, the
  /// questions are left again for the prompt, whatever happened: the user may not be looking at
  /// the terminal, and the next message would go to them.
  private func giveCodexQuestion(
    _ answer: AgentAnswer, request: AgentRequest, written: inout [[UInt8]]
  ) async -> Outcome {
    let id = request.id
    guard case .questions(let questions) = request.content, questions.count == 1,
      let question = questions.first, case .answers(let answers) = answer, answers.count == 1,
      let response = answers.first
    else { return .notAnswerable }
    switch response {
    case .option(let index) where question.options.indices.contains(index): break
    case .text(let text)
    where question.allowsFreeText && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
      break
    default: return .notAnswerable
    }
    guard let initial = await screen(id.sessionID) else { return .terminalUnavailable }
    var opened = false
    if !AgentPanelRecognition.showsCodexQuestions(screen: initial) {
      // Behind the prompt: only an idle prompt may be left for it, never another dialog.
      guard !AgentPanelRecognition.showsPanel(screen: initial),
        AgentDialogScreen(screen: initial) == nil, await tracker.isFirstRequest(id)
      else { return .otherDialog }
      guard await write(id.sessionID, TerminalKeys.shiftLeft) else { return .terminalUnavailable }
      written.append(TerminalKeys.shiftLeft)
      opened = true
    }
    let typed = await typeCodexAnswer(response, to: question, id: id, written: &written)
    var confirmed = false
    if typed == .sent { confirmed = await codexAnswerTaken(question, id: id) }
    if opened, let current = await screen(id.sessionID),
      AgentPanelRecognition.showsCodexQuestions(screen: current),
      await write(id.sessionID, TerminalKeys.shiftRight)
    {
      written.append(TerminalKeys.shiftRight)
    }
    guard typed == .sent else { return typed }
    guard confirmed else { return .interrupted }
    await tracker.answerSent(id)
    return .sent
  }

  /// Types the answer into the question's panel, up to its Return: `.sent` once that is written.
  private func typeCodexAnswer(
    _ response: AgentQuestionAnswer, to question: AgentQuestion, id: AgentRequestID,
    written: inout [[UInt8]]
  ) async -> Outcome {
    switch response {
    case .option(let index):
      let target = index + 1
      guard let initialDialog = await codexQuestionDialog(question, id: id),
        var pointed = initialDialog.pointedOption
      else { return .otherDialog }
      while pointed != target {
        let key = pointed < target ? TerminalKeys.downArrow : TerminalKeys.upArrow
        let expected = pointed + (pointed < target ? 1 : -1)
        guard await tracker.isFirstRequest(id), await write(id.sessionID, key) else {
          return .interrupted
        }
        written.append(key)
        guard let dialog = await codexQuestionDialog(question, id: id, pointed: expected),
          let next = dialog.pointedOption
        else { return .interrupted }
        pointed = next
      }
    case .text(let text):
      guard await codexQuestionShown(question, id: id) else { return .otherDialog }
      // Read again right before the paste: the question still drawn, its field empty — words
      // left there would be added to, and a panel gone would send them to the prompt.
      guard await tracker.isFirstRequest(id), let before = await screen(id.sessionID),
        Self.codexFieldIsEmpty(question, on: before)
      else { return .otherDialog }
      // A paste goes to the question's own field, whichever choice is pointed at.
      let key = TerminalKeys.bracketedPaste(text)
      guard await write(id.sessionID, key) else { return .terminalUnavailable }
      written.append(key)
      await settle(id.sessionID)
      guard await codexFieldShows(text, of: question, id: id) else { return .interrupted }
    case .options:
      return .notAnswerable
    }
    guard await tracker.isFirstRequest(id), await write(id.sessionID, TerminalKeys.enter) else {
      return .interrupted
    }
    written.append(TerminalKeys.enter)
    return .sent
  }

  /// Whether the question's field is empty: "Other" not written into, or the placeholder of a
  /// question without choices.
  static func codexFieldIsEmpty(_ question: AgentQuestion, on screen: String) -> Bool {
    if !question.options.isEmpty {
      return AgentPanelRecognition.codexQuestion(question, on: screen) != nil
    }
    return AgentPanelRecognition.codexQuestionField(question, on: screen)
      == AgentPanelRecognition.codexFieldPlaceholder
  }

  /// Whether the question's field ends with `text`, its letters and digits — a long answer
  /// scrolls, and wraps beside the field's gutter.
  static func codexField(_ field: String, shows text: String) -> Bool {
    let significant = { (value: String) -> String in
      let kept = value.filter { $0.isLetter || $0.isNumber }
      return kept.isEmpty ? value.filter { !$0.isWhitespace } : kept
    }
    let words = significant(text)
    return !words.isEmpty && significant(field).hasSuffix(words.suffix(24))
  }

  private func codexFieldShows(
    _ text: String, of question: AgentQuestion, id: AgentRequestID
  ) async -> Bool {
    let start = ContinuousClock.now
    repeat {
      guard !Task.isCancelled, await tracker.isFirstRequest(id) else { return false }
      if let current = await screen(id.sessionID),
        let field = AgentPanelRecognition.codexQuestionField(question, on: current),
        Self.codexField(field, shows: text)
      {
        return true
      }
      do { try await sleep(Self.quietPeriod) } catch { return false }
    } while ContinuousClock.now - start < Self.confirmationLimit
    return false
  }

  /// Whether Codex took the answer after its Return: the question gone from its panel, twice
  /// read, or its reply in the rollout. Codex refuses some with a word in the footer instead.
  private func codexAnswerTaken(_ question: AgentQuestion, id: AgentRequestID) async -> Bool {
    let start = ContinuousClock.now
    var goneReadings = 0
    while ContinuousClock.now - start < unreadKeyLimit, !Task.isCancelled {
      guard await tracker.isFirstRequest(id) else { return true }
      await settle(id.sessionID)
      if let current = await screen(id.sessionID),
        !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        if Self.codexRefusals.contains(where: current.contains) { return false }
        goneReadings =
          AgentPanelRecognition.showsCodexQuestion(question, on: current) ? 0 : goneReadings + 1
        if goneReadings >= 2 { return true }
      }
      do { try await sleep(Self.quietPeriod) } catch { return false }
    }
    return false
  }

  /// What Codex 0.179 flashes in the footer of a question it does not submit.
  static let codexRefusals = [
    "Scroll to read the entire option", "Answer too long; shorten it before sending",
  ]

  /// The question's dialog of choices, once drawn — with `pointed` pointed at, if given.
  private func codexQuestionDialog(
    _ question: AgentQuestion, id: AgentRequestID, pointed: Int? = nil
  ) async -> AgentDialogScreen? {
    let start = ContinuousClock.now
    repeat {
      guard !Task.isCancelled, await tracker.isFirstRequest(id) else { return nil }
      if let text = await screen(id.sessionID),
        let dialog = AgentPanelRecognition.codexQuestion(question, on: text),
        pointed == nil || dialog.pointedOption == pointed
      {
        return dialog
      }
      do { try await sleep(Self.quietPeriod) } catch { return nil }
    } while ContinuousClock.now - start < Self.confirmationLimit
    return nil
  }

  /// Whether the question's panel is drawn: its choices, or its title over a field alone.
  private func codexQuestionShown(_ question: AgentQuestion, id: AgentRequestID) async -> Bool {
    let start = ContinuousClock.now
    repeat {
      guard !Task.isCancelled, await tracker.isFirstRequest(id) else { return false }
      if let text = await screen(id.sessionID),
        AgentPanelRecognition.showsCodexQuestion(question, on: text)
      {
        return true
      }
      do { try await sleep(Self.quietPeriod) } catch { return false }
    } while ContinuousClock.now - start < Self.confirmationLimit
    return false
  }

  /// How long a dialog redrawn after the last key may still show what that key answers.
  public static let confirmationLimit: Duration = .seconds(3)
  /// How long an agent that has drawn nothing since the last key is waited for: until then, the
  /// key is still to be read, and the dialog it answers still drawn (#653). A key a dialog takes
  /// without drawing anything is reported only then: a card waiting costs less than a digit
  /// typed twice, the second one left in the prompt.
  public static let unreadKeyLimit: Duration = .seconds(60)

  /// Observe the real dialog after a permission hook, without typing any answer. Automatic
  /// review can finish without one; terminal input approvals may draw without an OSC notice.
  /// A form only announced is read too, for a while: the dialog drawn may be one no hook reports
  /// (#603). Made a request off the screen, that dialog is read until it goes.
  public func followPermissionDialog(_ id: AgentRequestID) async {
    var formReadings = 0
    while !Task.isCancelled, let reading = await tracker.screenReading(for: id) {
      if reading == .announcedForm {
        // Computer Use draws its form as Codex announces it: a form still unread by then is
        // another, filled in the terminal.
        guard formReadings < Self.announcedFormReadings else { return }
        formReadings += 1
      }
      if let before = await screen(id.sessionID), await tracker.catchUp(id.sessionID),
        !Task.isCancelled, let after = await screen(id.sessionID)
      {
        if reading == .unreportedDialog {
          // Another app asked in its place, or its form gone.
          if await !tracker.dialogUnreportedOnScreen(after, readBefore: before, in: id.sessionID) {
            await tracker.unreportedDialogGone(after, readBefore: before, isFor: id)
          }
          do { try await sleep(Self.startupDialogPollInterval) } catch { return }
          continue
        }
        if await tracker.dialogOnScreen(after, readBefore: before, isFor: id) { return }
        if await tracker.dialogUnreportedOnScreen(after, readBefore: before, in: id.sessionID) {
          return
        }
        // Drawn, but not to be told apart: shown to be answered in the terminal, and still read
        // until it is told apart, or settled.
        await tracker.dialogUnnamedOnScreen(after, readBefore: before, isFor: id)
      }
      do { try await sleep(Self.startupDialogPollInterval) } catch { return }
    }
  }

  /// Reads which request the dialog on screen is, when it may not be the first: its card then is
  /// the one shown, before anyone answers another. Nothing is typed. `isAnswering` is asked last: a
  /// queue moved under an answer being typed would leave its request there.
  public func nameDialog(
    in session: SessionID, isAnswering: @Sendable () async -> Bool = { false }
  ) async -> Bool {
    guard await tracker.mayNameDialog(in: session), let before = await screen(session),
      await tracker.drawnDialog(before, in: session) != nil, await tracker.catchUp(session),
      let after = await screen(session), await !isAnswering()
    else { return false }
    return await tracker.nameDialogOnScreen(after, readBefore: before, in: session)
  }

  /// Whether the imports asked about are others, or asked no more: not the same files wrapped
  /// another way by a pane resized.
  static func importsChanged(
    _ current: AgentDialogScreen.ExternalImports?, from original: AgentDialogScreen.ExternalImports?
  ) -> Bool {
    guard let current, let original else { return (current == nil) != (original == nil) }
    return !current.lists(original.message)
  }

  /// Reads which dialog of its start a session waits on, off its screen: one its keymap answers
  /// — an update offered — takes the place of the request that only guessed one is there.
  ///
  /// Whether the screen shows a dialog: options numbered, one pointed at, near the bottom — or an
  /// MCP server's confirmation, a folder to trust, external imports to allow, or a panel of words
  /// not known that ends on the keys that confirm it: a CLI that words its dialog anew is still
  /// shown to wait, answered in the terminal. Anything else is an agent still starting:
  /// Claude Code draws its banner before its hooks run, and on a busy Mac, dozens of sessions
  /// resumed together take far longer than the guess waits to draw their prompt (#474).
  @discardableResult
  public func readStartupDialog(_ id: AgentRequestID) async -> Bool {
    guard let text = await screen(id.sessionID) else { return false }
    await tracker.startupDialogOnScreen(text, isFor: id)
    return AgentDialogScreen(screen: text) != nil
      || AgentPanelRecognition.awaitsConfirmation(screen: text)
  }

  /// Reads the dialog of a session's start again and again, as long as it waits: it may be drawn
  /// after the guess, and it goes when answered in the terminal — the card with it.
  /// `dialogDrawn` is called once, when the screen first shows a dialog: only then is one known
  /// to wait there.
  public func followStartupDialog(
    _ id: AgentRequestID, dialogDrawn: @escaping @Sendable () async -> Void = {}
  ) async {
    var isDrawn = false
    while await tracker.waitsOnStartupDialog(id), !Task.isCancelled {
      if await readStartupDialog(id), !isDrawn {
        isDrawn = true
        await dialogDrawn()
      }
      do {
        try await sleep(Self.startupDialogPollInterval)
      } catch {
        return
      }
    }
  }

  /// How often the screen of a start that waits is read again.
  public static let startupDialogPollInterval: Duration = .seconds(1)
  /// How many times a form only announced is read for a dialog no hook reports (#603).
  static let announcedFormReadings = 10

  /// How long a redraw is given before the screen is read again: the terminal is held a row
  /// shorter for a quarter of a second, then given its size back, and the agent draws for both.
  public static let redrawWait: Duration = .milliseconds(400)

  /// How many times the screen is read again after a redraw, `redrawWait` apart, until it shows
  /// the dialog: a hosted session's redraw is only asked of its host, and a busy Mac's agent may
  /// draw long after its terminal was given its size back.
  public static let redrawReadings = 3

  /// How often the screen is read for a dialog not drawn yet (#830).
  public static let dialogWait: Duration = .milliseconds(100)
  /// How many times it is at most: an agent's hook announces its request a moment before the agent
  /// draws it. Then the user is sent to the session.
  public static let dialogReadings = 30
  /// How long it is at most, however long each reading of a long history takes.
  static let dialogLimit: Duration = .seconds(3)
  /// How many readings in a row may show one same dialog that does not offer the answer: drawn
  /// whole by then, it never will.
  static let otherDialogReadings = 5

  /// What the session's terminal shows, and whether it is a later reading than the first: drawn
  /// again, or its dialog waited for.
  private func readScreen(answering answer: AgentAnswer, to id: AgentRequestID) async
    -> (text: String?, isReread: Bool)
  {
    let read = await readScreenRedrawn(answering: answer, to: id)
    guard await !screen(read.text, answers: answer, to: id),
      let drawn = await awaitDialog(answering: answer, to: id)
    else { return read }
    return (drawn, true)
  }

  /// The tallest dialog a terminal is enlarged for, in lines of what it asks: past it, the answer
  /// is given in the terminal.
  static let tallestDialog = 200

  /// Room for what a dialog asks, for its options — the one that allows a prefix repeats the
  /// command — and for its title and its footer.
  static func rows(forDialogOf lines: Int) -> Int {
    2 * lines + 30
  }

  /// The screen once its dialog is drawn whole in a terminal made taller, the same twice in a row
  /// whatever else moves on screen, the second reading taken even past the limit;
  /// `nil` when it is not in time.
  private func readWholeDialog(in id: SessionID) async -> String? {
    var previous: AgentDrawnDialog?
    let start = ContinuousClock.now
    for _ in 0..<Self.dialogReadings
    where previous != nil || ContinuousClock.now - start < Self.dialogLimit {
      do {
        try await sleep(Self.dialogWait)
      } catch {
        return nil
      }
      guard let text = await screen(id), let dialog = await tracker.drawnDialog(text, in: id)
      else {
        previous = nil
        continue
      }
      if dialog == previous { return text }
      previous = dialog
    }
    return nil
  }

  /// The screen once it shows the dialog `answer` is given to, answered before the agent drew it
  /// (#830); `nil` when it is not drawn in time, or when the requests of the session change
  /// meanwhile: the dialog drawn next may then be another's.
  private func awaitDialog(answering answer: AgentAnswer, to id: AgentRequestID) async -> String? {
    guard let asked = await tracker.state(for: id.sessionID)?.requests, asked.first?.id == id
    else { return nil }
    var other: AgentDialogScreen?
    var otherReadings = 0
    let start = ContinuousClock.now
    for _ in 0..<Self.dialogReadings where ContinuousClock.now - start < Self.dialogLimit {
      do {
        try await sleep(Self.dialogWait)
      } catch {
        return nil
      }
      let text = await screen(id.sessionID)
      if await screen(text, answers: answer, to: id) {
        // Whatever the agent reported before drawing it is known once the log is read to its end,
        // and the dialog must still be there: one drawn for another request is not answered.
        guard await tracker.catchUp(id.sessionID), await isAsked(asked, in: id.sessionID)
        else { return nil }
        let settled = await screen(id.sessionID)
        guard
          await tracker.dialogScreen(settled, in: id.sessionID)
            == tracker.dialogScreen(text, in: id.sessionID)
        else { continue }
        return settled
      }
      guard await isAsked(asked, in: id.sessionID) else { return nil }
      let drawn = await tracker.dialogScreen(text, in: id.sessionID)
      otherReadings = drawn != nil && drawn == other ? otherReadings + 1 : 0
      other = drawn
      guard otherReadings < Self.otherDialogReadings else { return nil }
    }
    return nil
  }

  /// Whether the session still asks exactly `requests`, none added, settled or changed.
  private func isAsked(_ requests: [AgentRequest], in id: SessionID) async -> Bool {
    let now = await tracker.state(for: id)?.requests ?? []
    return now.map(\.id) == requests.map(\.id) && now.map(\.content) == requests.map(\.content)
  }

  /// What the session's terminal shows, and whether it was drawn again first: when the dialog
  /// that takes `answer` is not read off it — none, or another's left over — and the history it
  /// is replayed from was trimmed (#563). A dialog is drawn once; an agent that draws by
  /// differences then sends only what changes — ten hours of a spinner later, the history kept
  /// holds the spinner, not the dialog still drawn under it.
  private func readScreenRedrawn(answering answer: AgentAnswer, to id: AgentRequestID) async
    -> (text: String?, isReread: Bool)
  {
    var text = await screen(id.sessionID)
    guard await !screen(text, answers: answer, to: id), await redraw(id.sessionID) else {
      return (text, false)
    }
    for _ in 0..<Self.redrawReadings {
      do {
        try await sleep(Self.redrawWait)
      } catch {
        break
      }
      await settle(id.sessionID)
      text = await screen(id.sessionID)
      if await screen(text, answers: answer, to: id) { break }
    }
    return (text, true)
  }

  /// Whether `text` shows a dialog the keys of `answer` are read off.
  private func screen(_ text: String?, answers answer: AgentAnswer, to id: AgentRequestID) async
    -> Bool
  {
    let drawn = await tracker.dialogScreen(text, in: id.sessionID)
    return await !(tracker.keystrokes(for: answer, to: id, screen: drawn) ?? []).isEmpty
  }

  /// Whether the dialog, read again, asks for `keys` and nothing else — waited for up to
  /// `settleLimit`, the key before having to be read and drawn first.
  private func screenAsks(_ keys: [[UInt8]], of answer: AgentAnswer, to id: AgentRequestID) async
    -> Bool
  {
    let start = ContinuousClock.now
    while true {
      let drawn = await tracker.dialogScreen(await screen(id.sessionID), in: id.sessionID)
      let left = await tracker.keystrokesLeft(for: answer, to: id, screen: drawn)
      if left == keys { return true }
      // A preview already pointing at the requested choice still accepts its digit again.
      if keys.count >= 2, keys[1] == TerminalKeys.enter,
        keys[0].count == 1, (49...57).contains(keys[0][0]), left == Array(keys.dropFirst())
      {
        return true
      }
      guard ContinuousClock.now - start < Self.settleLimit else { return false }
      do {
        try await sleep(Self.quietPeriod)
      } catch {
        return false
      }
    }
  }

  /// Returns once the terminal has been silent for `quietPeriod`, or after `settleLimit`.
  private func settle(_ id: SessionID) async {
    let start = ContinuousClock.now
    repeat {
      do {
        try await sleep(Self.quietPeriod)
      } catch {
        return
      }
      guard let last = await lastOutput(id), ContinuousClock.now - last < Self.quietPeriod else {
        return
      }
    } while ContinuousClock.now - start < Self.settleLimit
  }
}

/// What a screen showed in place of the dialog an answer was for (#915): why it was not typed, for
/// a diagnostic that must not hold what was on screen.
public enum AgentDialogSeen: String, Hashable, Sendable, DiagnosticTokenConvertible {
  case noScreen
  case noDialog
  /// Drawn without all of what it asks, its terminal too short.
  case cutShort
  /// A dialog, of no kind that is read.
  case unread
  /// Read, and no request reported is it.
  case unknownRequest
  /// Read, and another request's.
  case otherRequest
  /// Read, and as fit for another request.
  case severalRequests
  /// Read as the request's, after a request was taken away on a guess.
  case trackLost
  /// Read as the request's, too late: it changed meanwhile, or the log was not read in time.
  case itsOwn
}

extension AgentAnswer {
  /// The kind of answer, for a diagnostic that must not hold what was answered.
  var diagnosticToken: DiagnosticToken {
    switch self {
    case .allowOnce: return "allowOnce"
    case .allowAlways: return "allowAlways"
    case .allowEverywhere: return "allowEverywhere"
    case .deny: return "deny"
    case .answers: return "answers"
    case .approvePlan: return "approvePlan"
    case .rejectPlan: return "rejectPlan"
    case .skipUpdate: return "skipUpdate"
    case .chatAboutThis: return "chatAboutThis"
    case .trustFolder: return "trustFolder"
    case .allowImports: return "allowImports"
    case .disableImports: return "disableImports"
    }
  }
}

extension AgentAnswer {
  /// What a failure report says of this answer: a text the user typed by its length only, as
  /// the key traces already do. Options, choices and refusals are kept, to reproduce the case.
  /// The shortest typed text taken out of a report's screens.
  static let shortestOmittedText = 3

  public var reported: String {
    guard case .answers(let answers) = self else { return String(reflecting: self) }
    let each = answers.map { answer -> String in
      guard case .text(let text) = answer else { return String(reflecting: answer) }
      return ".text(<\(text.count) characters omitted>)"
    }
    return ".answers([\(each.joined(separator: ", "))])"
  }

  /// A screen with the text the user typed taken out where it shows whole: what the field of
  /// the dialog echoes. A text wrapped over several lines may still show in part. A text of one
  /// or two characters, `y` or `2`, says nothing of the user and stays: taken out, every such
  /// letter of the screen would go with it.
  public func withoutTypedText(_ screen: String) -> String {
    guard case .answers(let answers) = self else { return screen }
    return answers.reduce(screen) { screen, answer in
      guard case .text(let text) = answer, text.count >= Self.shortestOmittedText else {
        return screen
      }
      return screen.replacingOccurrences(of: text, with: "<typed text omitted>")
    }
  }
}
