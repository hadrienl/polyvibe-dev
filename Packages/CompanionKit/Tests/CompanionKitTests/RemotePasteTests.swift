import CompanionCore
import Foundation
import Testing

@Suite("Pasting in the phone's composer (#728)")
struct RemotePasteTests {
  @Test("Text and links paste as text, text even when it comes with an image")
  func text() {
    #expect(RemotePaste(typeIdentifiers: ["public.utf8-plain-text"]) == .text)
    #expect(RemotePaste(typeIdentifiers: ["public.rtf", "public.utf8-plain-text"]) == .text)
    #expect(RemotePaste(typeIdentifiers: ["public.html", "public.png"]) == .text)
    #expect(RemotePaste(typeIdentifiers: ["public.url"]) == .text)
    #expect(RemotePaste(typeIdentifiers: ["public.file-url"]) == .text)
  }

  @Test("An image alone joins the message as one")
  func image() {
    #expect(
      RemotePaste(typeIdentifiers: ["com.apple.uikit.image", "public.png", "public.jpeg"]) == .image
    )
    #expect(RemotePaste(typeIdentifiers: ["public.heic"]) == .image)
    // Safari copies an image with its address.
    #expect(RemotePaste(typeIdentifiers: ["public.jpeg", "public.url"]) == .image)
  }

  @Test("Any other file joins under its own type; nothing readable stays text")
  func file() {
    #expect(
      RemotePaste(typeIdentifiers: ["com.adobe.pdf"]) == .file(typeIdentifier: "com.adobe.pdf"))
    #expect(
      RemotePaste(typeIdentifiers: ["com.apple.quicktime-movie"])
        == .file(typeIdentifier: "com.apple.quicktime-movie"))
    #expect(RemotePaste(typeIdentifiers: []) == .text)
    #expect(RemotePaste(typeIdentifiers: ["dyn.ah62d4rv4ge80"]) == .text)
    // Copied in Files, with its location.
    #expect(
      RemotePaste(typeIdentifiers: ["com.adobe.pdf", "public.file-url"])
        == .file(typeIdentifier: "com.adobe.pdf"))
    #expect(
      RemotePaste(typeIdentifiers: ["public.file-url", "com.adobe.pdf"])
        == .file(typeIdentifier: "com.adobe.pdf"))
    // Files whose type is text, and an image no decoder reads.
    #expect(RemotePaste(typeIdentifiers: ["public.json"]) == .file(typeIdentifier: "public.json"))
    #expect(
      RemotePaste(typeIdentifiers: ["public.comma-separated-values-text"])
        == .file(typeIdentifier: "public.comma-separated-values-text"))
    #expect(
      RemotePaste(typeIdentifiers: ["public.svg-image"])
        == .file(typeIdentifier: "public.svg-image"))
  }

  @Test("A pasted file keeps its name, given its type's extension when it has none")
  func names() {
    #expect(
      RemotePaste.fileName(suggested: "Report", typeIdentifier: "com.adobe.pdf", fallback: "f")
        == "Report.pdf")
    #expect(
      RemotePaste.fileName(suggested: "Report.pdf", typeIdentifier: "com.adobe.pdf", fallback: "f")
        == "Report.pdf")
    #expect(
      RemotePaste.fileName(suggested: " ", typeIdentifier: "com.adobe.pdf", fallback: "pasted")
        == "pasted.pdf")
    #expect(
      RemotePaste.fileName(suggested: nil, typeIdentifier: "dyn.ah62d4rv4ge80", fallback: "pasted")
        == "pasted")
  }
}
