import Testing

@testable import VibePresentation

@Suite("A conversation another program holds open (#943)")
struct ConversationOpenElsewhereTests {
  @Test(
    "Codex's refusal is recognised, wherever the terminal breaks it",
    arguments: [
      ["thread 0199-abc already has an active writer"],
      [
        "ERROR: Failed to resume session from rollout.jsonl: thread/resume failed during TUI",
        "bootstrap: thread/resume failed: thread 0199-abc already has an acti", "ve writer",
      ],
      ["Error: Thread 0199-abc Already has an active", "writer (code -32600)", "exit"],
    ])
  func recognised(_ lines: [String]) {
    #expect(ConversationOpenElsewhere.isSaid(in: lines))
  }

  @Test(
    "Any other end is not",
    arguments: [
      [], ["No conversation found with session ID: 0199-abc"],
      ["thread 0199-abc not found"], ["active writer"],
    ])
  func others(_ lines: [String]) {
    #expect(!ConversationOpenElsewhere.isSaid(in: lines))
  }
}
