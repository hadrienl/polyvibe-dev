import CompanionCore
import UIKit
import UniformTypeIdentifiers

/// The composer's field told what to do with a paste that is not text (#728): its Paste — the
/// edit menu's, the keyboard's, ⌘V — hands an image or a file to `receive`, to join the next
/// message, and text goes in at the cursor as it always did. The clipboard is read only then, on
/// the user's Paste.
///
/// SwiftUI has no paste hook for a `TextField` on iOS 26 — `pasteDestination` and
/// `onPasteCommand` arrive with iOS 27 and do not reach a text field either — so the field's own
/// `UITextView` is given a paste delegate when it is focused. A text view offers Paste for an image
/// or a file only when it edits text attributes — a `pasteConfiguration` naming them does not make
/// it offer Paste — and editing attributes adds Format, bold and italic, to its edit menu, which no
/// responder SwiftUI leaves to the application can take away. So the field edits attributes only
/// while the clipboard holds an image or a file, as said by what UIPasteboard tells without the
/// clipboard being read: Format shows only then. The delegate takes the image or the file away from
/// the text, and pastes the rest without attributes, as the message is plain text.
@MainActor
final class ComposerPaste: NSObject, UITextPasteDelegate {
  /// An item of the clipboard that is an image or a file, with what it is.
  var receive: (NSItemProvider, RemotePaste) -> Void = { _, _ in }

  private weak var field: UITextView?

  override init() {
    super.init()
    // The clipboard changed in the application, or perhaps in another one while it was away.
    for name in [UIPasteboard.changedNotification, UIApplication.didBecomeActiveNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(followClipboard), name: name, object: nil)
    }
  }

  /// Gives the focused field this paste: it is the first responder once focused. Nothing when it is
  /// not a text view, as a later SwiftUI may make it: Paste then takes text alone, as before.
  func attachToFocusedField() {
    UIResponder.reportedFirstResponder = nil
    UIApplication.shared.sendAction(
      #selector(UIResponder.reportAsFirstResponder(_:)), to: nil, from: nil, for: nil)
    defer { UIResponder.reportedFirstResponder = nil }
    guard let field = UIResponder.reportedFirstResponder as? UITextView else { return }
    field.pasteDelegate = self
    // What else editing attributes brings, which a plain message can't carry: Genmoji, sent as
    // a stray character, the formatting panel, and Writing Tools' rich text.
    field.supportsAdaptiveImageGlyph = false
    field.textFormattingConfiguration = nil
    field.allowedWritingToolsResultOptions = .plainText
    self.field = field
    followClipboard()
  }

  /// Paste offered for an image or a file only when the clipboard holds one. Its kinds and count
  /// alone are looked at: iOS asks the user only when its content is read.
  @objc private func followClipboard() {
    let clipboard = UIPasteboard.general
    field?.allowsEditingTextAttributes =
      clipboard.hasImages
      || (clipboard.numberOfItems > 0 && !clipboard.hasStrings && !clipboard.hasURLs)
  }

  /// Numbers the items pasted, which come in the same second: never twice the same name.
  func nextNumber() -> Int {
    pasted += 1
    return pasted
  }

  private var pasted = 0

  func textPasteConfigurationSupporting(
    _ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting,
    transform item: any UITextPasteItem
  ) {
    let kind = RemotePaste(typeIdentifiers: item.itemProvider.registeredTypeIdentifiers)
    guard kind != .text else {
      item.setDefaultResult()
      return
    }
    receive(item.itemProvider, kind)
    item.setNoResult()
  }

  /// The text pasted in the field's own font, without the bold or the links it was copied with.
  func textPasteConfigurationSupporting(
    _ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting,
    combineItemAttributedStrings itemStrings: [NSAttributedString],
    for textRange: UITextRange
  ) -> NSAttributedString {
    // An image within the text copied pastes as the attachment's placeholder: left out.
    let text = itemStrings.map(\.string).joined().replacingOccurrences(of: "\u{FFFC}", with: "")
    let attributes = (textPasteConfigurationSupporting as? UITextView)?.typingAttributes ?? [:]
    return NSAttributedString(string: text, attributes: attributes)
  }

  /// The image a paste hands over, whatever its format.
  static func image(from provider: NSItemProvider) async -> UIImage? {
    guard provider.canLoadObject(ofClass: UIImage.self) else { return nil }
    return await withCheckedContinuation { continuation in
      _ = provider.loadObject(ofClass: UIImage.self) { image, _ in
        continuation.resume(returning: image as? UIImage)
      }
    }
  }
}

extension UIResponder {
  fileprivate static weak var reportedFirstResponder: UIResponder?

  /// Sent to the first responder: it is the one that receives it.
  @objc fileprivate func reportAsFirstResponder(_ sender: Any?) {
    UIResponder.reportedFirstResponder = self
  }
}
