import Testing

@testable import VibeApplication

@Suite("A panel of the agent's terminal, read from its screen (#219)")
struct AgentPanelRecognitionTests {
  @Test("The panels of Claude Code and Codex end on the keys that close them")
  func panels() {
    #expect(
      AgentPanelRecognition.showsPanel(
        screen: """
          Manage MCP servers
          ❯ ⚠ figma          needs authentication
          ↑/↓ to navigate · Enter to confirm · Esc to cancel

          """))
    #expect(
      AgentPanelRecognition.showsPanel(
        screen: "Select Model\n› 1. GPT-5.6-Sol\n  2. GPT-5.5\nenter select · esc back"))
    #expect(AgentPanelRecognition.showsPanel(screen: "Press Esc to go back"))
  }

  @Test("The asynchronous Codex question panel is recognized while the agent works")
  func codexQuestionPanel() {
    let screen = """
      Working (19m 38s • esc to interrupt)
      Which port?

      › 1. 8080
        2. 3000
        3. Other

      enter submit   ^] skip   ⇧→ main prompt
      """
    let question = AgentQuestion(
      header: nil, text: "Which port?", options: [.init(label: "8080"), .init(label: "3000")])
    #expect(AgentPanelRecognition.showsPanel(screen: screen))
    #expect(AgentPanelRecognition.codexQuestion(question, on: screen)?.pointedOption == 1)
    #expect(
      AgentPanelRecognition.codexQuestion(
        question, on: screen.replacingOccurrences(of: "Which port?", with: "Which name?")) == nil)
    #expect(!AgentPanelRecognition.showsPanel(screen: screen + "\n› Main prompt"))
  }

  @Test("Codex 0.179's own screens: two questions of one call, each known in turn")
  func codexRecordedQuestions() {
    // Taken from a real Codex 0.179 in a terminal of 120 columns, its questions asked with
    // `request_user_input_async`: the transcript repeats them above the panel.
    let transcript = """
      • I’ll run the terminal client test as specified.

      ? Which port?
        • 8080
        • 3000
      ? Which name?

          ▸ Running sleep 75

      """
    let collapsed =
      transcript + """
        • Working (49s • esc to interrupt) · 1 background terminal running · /ps to view · /stop to close

        • Queued follow-up inputs
          ? 2 questions
            ⇧← to answer

        › Ask Codex to do anything

          GPT-6.2-Sol low · ~/project · Test terminal client
          ← for agents · ? for shortcuts                                         ⚠ 2 warnings · f2 to view
        """
    let port = AgentQuestion(
      header: nil, text: "Which port?", options: [.init(label: "8080"), .init(label: "3000")])
    let name = AgentQuestion(header: nil, text: "Which name?", options: [])
    #expect(!AgentPanelRecognition.showsCodexQuestions(screen: collapsed))
    #expect(!AgentPanelRecognition.showsPanel(screen: collapsed))
    #expect(AgentDialogScreen(screen: collapsed) == nil)
    #expect(!AgentPanelRecognition.showsCodexQuestion(name, on: collapsed))

    let first =
      transcript + """
        • Working (4s • esc to interrupt)

        • Queued follow-up inputs

          1 of 2

          Which port?

          › 1. 8080
            2. 3000
            3. Other

          enter submit   ⌃] skip   ⇧→ main prompt   ⇧← next question
        """
    #expect(AgentPanelRecognition.codexQuestion(port, on: first)?.pointedOption == 1)
    #expect(!AgentPanelRecognition.showsCodexQuestion(name, on: first))

    let second =
      transcript + """
        ↪ Re: Which port?
          3000

        • Working (6s • esc to interrupt) · 1 background terminal running · /ps to view · /stop to close

        • Queued follow-up inputs

          Which name?

          Type your answer

          enter submit   ⌃] skip   ⇧→ main prompt
        """
    #expect(AgentPanelRecognition.showsCodexQuestion(name, on: second))
    #expect(AgentPanelRecognition.codexQuestion(port, on: second) == nil)
    let typed = second.replacingOccurrences(of: "Type your answer", with: "Hello Polyvibe")
    #expect(AgentPanelRecognition.showsCodexQuestion(name, on: typed))
  }

  @Test("A Codex question without choices is known by its title over its field")
  func codexFreeformQuestion() {
    // Codex 0.179's `freeform_question` snapshot.
    let screen = """
      • Queued follow-up inputs

        1 of 2

        Which way?

        Type your answer

        enter submit   ⌃] skip   ⇧→ main prompt   ⇧← next question
      """
    let question = AgentQuestion(header: nil, text: "Which way?", options: [])
    #expect(AgentPanelRecognition.showsCodexQuestion(question, on: screen))
    let other = AgentQuestion(header: nil, text: "Which name?", options: [])
    #expect(!AgentPanelRecognition.showsCodexQuestion(other, on: screen))
    #expect(!AgentPanelRecognition.showsCodexQuestion(question, on: "Which way?\n\n› Write tests"))
  }

  @Test("Claude Code's menu of the limit is known by its options, whatever their order (#721)")
  func limitMenu() {
    #expect(
      AgentPanelRecognition.showsLimitMenu(
        screen: """
          Usage limit reached · set to continue automatically at 12:10am
          ────
          What do you want to do?

          ❯ 1. Stop and wait for limit to reset
            2. Wait here, then continue automatically shortly
            3. Your organization is out of usage credits. Contact your admin to add more.

          Enter to confirm · Esc to cancel
          """))
    #expect(
      AgentPanelRecognition.showsLimitMenu(
        screen: """
          What do you want to do?
            1. Switch to Sonnet
          ❯ 2. Wait here, then continue automatically at 12:10am
          Enter to confirm · Esc to cancel
          """))
    // Another panel, and the menu's words above a prompt at rest.
    #expect(
      !AgentPanelRecognition.showsLimitMenu(
        screen: "Select model\n❯ 1. Default\n  2. Sonnet\nEnter to confirm · Esc to cancel"))
    #expect(
      !AgentPanelRecognition.showsLimitMenu(
        screen: "1. Stop and wait for limit to reset\nEsc to cancel\n────\n❯ \n────"))
    // The menu's words in what the agent wrote, above another panel.
    #expect(
      !AgentPanelRecognition.showsLimitMenu(
        screen: """
          1. Stop and wait for limit to reset
          ────
          Select model
          ❯ 1. Default
          Enter to confirm · Esc to cancel
          """))
  }

  @Test("A prompt at rest, a turn under way, or a hint gone up the screen is no panel")
  func noPanel() {
    #expect(!AgentPanelRecognition.showsPanel(screen: "❯ \n? for shortcuts"))
    #expect(!AgentPanelRecognition.showsPanel(screen: "✻ Thinking… (esc to interrupt)"))
    #expect(!AgentPanelRecognition.showsPanel(screen: "› Ask Codex to do anything\n← for agents"))
    let scrolled = "Esc to cancel\n" + (1...8).map { "line \($0)" }.joined(separator: "\n")
    #expect(!AgentPanelRecognition.showsPanel(screen: scrolled))
    #expect(!AgentPanelRecognition.showsPanel(screen: ""))
    // The agent's own words, above the prompt at rest (#319).
    #expect(
      !AgentPanelRecognition.showsPanel(
        screen: "Then press Esc to exit the editor.\n────\n❯ \n────\n  ⏵⏵ auto mode on"))
    #expect(
      !AgentPanelRecognition.showsPanel(
        screen: "Esc to cancel, as the menu says.\n› Ask Codex to do anything\n← for agents"))
  }

  @Test("Prompts queued: Claude Code offers to send them now, whatever keys it is bound to (#341)")
  func sendNowHint() {
    let queued = """
      ✻ Running… (esc to interrupt)
        ⎿  Two messages
      ────
      ❯ 
      ────
        Press up to edit queued messages · ctrl+x ctrl+s to send now
      """
    #expect(AgentPanelRecognition.showsSendNowHint(screen: queued))
    #expect(
      AgentPanelRecognition.showsSendNowHint(
        screen: queued.replacing("ctrl+x ctrl+s", with: "ctrl+g")))
    #expect(!AgentPanelRecognition.showsSendNowHint(screen: "────\n❯ \n────\n  ? for shortcuts"))
    #expect(!AgentPanelRecognition.showsSendNowHint(screen: "✻ Thinking… (esc to interrupt)"))
    #expect(
      !AgentPanelRecognition.showsSendNowHint(
        screen: "Manage MCP servers\n❯ figma\nEnter to confirm · Esc to cancel"))
    #expect(!AgentPanelRecognition.showsSendNowHint(screen: ""))
    // The same words above the prompt — the agent's, or a message queued — are no offer.
    #expect(
      !AgentPanelRecognition.showsSendNowHint(
        screen: """
          Claude Code shows ctrl+x ctrl+s to send now.
          ✻ Running… (esc to interrupt)
          ────
          ❯ 
          ────
            ? for shortcuts
          """))
    #expect(!AgentPanelRecognition.showsSendNowHint(screen: "Press ctrl+x ctrl+s to send now"))
  }

  @Test("The prompts queued are offered under a rule holding the session's name")
  func sendNowUnderNamedRule() {
    let screen = """
      ───────── Deploy ─
      ❯ next
      ──────────────────
        Press up to edit queued messages · ctrl+x ctrl+s to send now
      """
    #expect(AgentPanelRecognition.showsSendNowHint(screen: screen))
  }

  @Test("A dialog that waits for the user, known or not, is told from an agent at work (#886)")
  func waitsForUser() {
    // Codex 0.179's question: its Escape interrupts, as a turn's does.
    let question = """
        Question 1/1 (1 unanswered)
        Which color?
        › 1. Red                Warm
          2. Blue               Cold
          3. None of the above  Optionally, add details in notes (tab)

        tab to add notes | enter to submit answer | esc to interrupt
      """
    #expect(!AgentPanelRecognition.showsPanel(screen: question))
    #expect(AgentPanelRecognition.waitsForUser(screen: question))
    let trust = """
        Your trust decision will be saved.

      › 1. Trust and continue
        2. Back to Agent Command Center

        enter continue · esc back · ⌃c quit
      """
    #expect(AgentPanelRecognition.waitsForUser(screen: trust))
    // Claude Code 2.1.358, once a turn ended: no option numbered, a key worded anew.
    let offer = """
        Make auto mode your default permission mode?

        ❯ Yes, set auto mode as my default permission mode
          No, keep manual mode

        enter to confirm · esc to decline
      """
    #expect(!AgentPanelRecognition.showsPanel(screen: offer))
    #expect(AgentPanelRecognition.waitsForUser(screen: offer))
    // What Codex 0.159.2 offers as it starts.
    let update = """
        Update available · 0.159.2 → 0.162.1

      › 1. Update now
        2. Skip
        3. Skip until next version

        enter continue · esc skip
      """
    #expect(!AgentPanelRecognition.showsPanel(screen: update))
    #expect(AgentPanelRecognition.waitsForUser(screen: update))
    let bare = """
      › 1. Yes, continue
        2. No, quit

        Press enter to continue
      """
    #expect(AgentPanelRecognition.waitsForUser(screen: bare))
    // A draft of several lines, in the prompt of an agent at work.
    let rule = String(repeating: "─", count: 80)
    let draft = """
      \(rule)
      ❯ Click the button
        then press enter to go on
      \(rule)
        ⏸ manual mode on · esc to interrupt
      """
    #expect(!AgentPanelRecognition.waitsForUser(screen: draft))
    // At work, and at rest under words that quote a hint.
    let working = """
      • Working (3s • esc to interrupt)

      › Ask Codex to do anything

        GPT-6-Astra default · /tmp/project
      """
    #expect(!AgentPanelRecognition.waitsForUser(screen: working))
    let quoting = """
      • Press enter to submit answer, or esc to cancel.

      › Ask Codex to do anything
      """
    #expect(!AgentPanelRecognition.waitsForUser(screen: quoting))
  }
}
