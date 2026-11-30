import Foundation

/// Bulk text belongs in an attachment before it makes a prompt expensive to lay out.
public enum LargePromptPolicy {
  public static let threshold = 1_000

  /// Ordinary typing and deletion remain edits. Bulk insertions also count the text retained
  /// around the replacement, so several smaller pastes cannot bypass the threshold.
  public static func shouldAttach(_ insertion: String, in text: String, replacing range: NSRange)
    -> Bool
  {
    let count = insertion.utf16.count
    guard count >= threshold || insertion.count > 1 else { return false }
    let length = text.utf16.count
    guard range.location <= length, range.length <= length - range.location else { return false }
    return count >= threshold || length - range.length + count >= threshold
  }
}
