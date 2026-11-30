/// The largest insertion left in a prompt editor before it is offered as a text attachment.
public enum LargePromptPolicy {
  /// UTF-16 matches AppKit's text offsets, including emoji and combining characters.
  public static let threshold = 8_000
}
