import Foundation

/// What the Mac asks UniformTypeIdentifiers about a file, written down for Windows and Linux,
/// which have no type system to ask (#484).
///
/// Small on purpose: the files a conversation joins, a link opens or a preview shows. An extension
/// it does not list is data — no kind, no page, no document — which is what the Mac answers for an
/// extension it does not know. Compiled everywhere: on the Mac a test holds every row it shares
/// with the Mac to what UTType answers there.
public enum FileTypeTable {
  public struct Entry: Hashable, Sendable {
    /// What a conversation shows it as: `MessageAttachment.kind(forExtension:)`.
    public var kind: MessageAttachment.Kind
    /// A page a web view shows: `LinkRouting.isPage`.
    public var isPage: Bool
    /// A document read by its application: `AttachmentOpening.canOpen`.
    public var isDocument: Bool
    /// A program, a script, an installer or a shortcut: opening it would run something, so it is
    /// neither opened nor previewed.
    public var launches: Bool
    /// Only Windows or Linux would run it: the Mac sees plain data in it, and the test does not
    /// compare it with UTType.
    public var launchesOutsideMacOnly: Bool
  }

  /// The row of a file's extension, case ignored; `nil` for an extension the table does not list.
  public static func entry(forExtension pathExtension: String) -> Entry? {
    byExtension[pathExtension.lowercased()]
  }

  /// What a block of a transcript holds, from its media type; `nil` for one the table does not
  /// list, as `UTType(mimeType:)` answers no known type for it.
  public static func kind(forMediaType mediaType: String) -> MessageAttachment.Kind? {
    byMediaType[mediaType.lowercased()]
  }

  public static var extensions: [String] { byExtension.keys.sorted() }
  public static var mediaTypes: [String] { byMediaType.keys.sorted() }

  private static let byExtension: [String: Entry] = {
    var table: [String: Entry] = [:]
    func add(
      _ extensions: [String], _ kind: MessageAttachment.Kind, page: Bool = false,
      document: Bool = false, launches: Bool = false, outsideMacOnly: Bool = false
    ) {
      for pathExtension in extensions {
        table[pathExtension] = Entry(
          kind: kind, isPage: page, isDocument: document, launches: launches || outsideMacOnly,
          launchesOutsideMacOnly: outsideMacOnly)
      }
    }
    // Pages.
    add(["html", "htm"], .text, page: true)
    add(["svg"], .image, page: true, document: true)
    add(["pdf"], .pdf, page: true, document: true)
    add(["webarchive"], .other, page: true)
    // Images, sounds and films.
    add(
      ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "ico"], .image,
      document: true)
    add(["mp3", "wav", "m4a", "aac", "flac", "ogg", "aiff"], .audio, document: true)
    // `ts` is a transport stream before it is TypeScript, on the Mac as here. Not `mkv`: macOS
    // knows it only once an application that plays it declares it.
    add(["mp4", "mov", "m4v", "avi", "webm", "ts"], .video, document: true)
    // Text and code read by their application.
    add(
      [
        "txt", "text", "md", "markdown", "log", "json", "xml", "yaml", "yml", "csv", "tsv", "rtf",
        "swift", "c", "h", "cpp", "hpp", "m", "mm", "java", "sql", "patch", "diff", "xcstrings",
      ], .text, document: true)
    // Text the Mac shows but does not hand to an application.
    add(["css", "toml", "ini", "cfg", "strings"], .text)
    // Archives: a preview shows what they hold, as Quick Look does; none is handed to its
    // application, which would unpack it (#490). Windows previews only what this table lists.
    add(["zip", "tar", "gz"], .other)
    // Office documents.
    add(
      [
        "doc", "docx", "odt", "pages", "xls", "xlsx", "ods", "numbers", "ppt", "pptx", "odp", "key",
      ], .other, document: true)
    // Scripts: text to read, never to open, since opening one runs it.
    add(
      [
        "py", "js", "mjs", "tsx", "rb", "sh", "zsh", "bash", "command", "php", "pl", "jnlp",
        "mobileconfig",
      ], .text, document: true, launches: true)
    // Programs, installers and shortcuts the Mac knows.
    add(
      ["exe", "url", "webloc", "inetloc", "fileloc", "pkg", "mpkg", "shortcut", "app", "jar"],
      .other,
      launches: true)
    // What Windows or Linux would run, install or hand to a program that runs it, and the Mac takes
    // for data. Windows previews only what this table lists besides (`AttachmentOpening`), so a
    // launcher missing here is still never previewed there.
    add(
      [
        "bat", "cmd", "com", "ps1", "psm1", "vbs", "vbe", "jse", "wsf", "wsh", "hta", "scr",
        "pif", "msi", "msp", "msc", "cpl", "reg", "inf", "chm", "scf", "lnk", "application",
        "appref-ms", "settingcontent-ms", "desktop", "appimage", "run", "deb", "rpm",
      ], .other, outsideMacOnly: true)
    return table
  }()

  private static let byMediaType: [String: MessageAttachment.Kind] = [
    "image/png": .image, "image/jpeg": .image, "image/gif": .image, "image/webp": .image,
    "image/heic": .image, "image/tiff": .image, "image/bmp": .image, "image/svg+xml": .image,
    "application/pdf": .pdf,
    "audio/mpeg": .audio, "audio/wav": .audio, "audio/aac": .audio, "audio/flac": .audio,
    "video/mp4": .video, "video/quicktime": .video, "video/webm": .video,
    "text/plain": .text, "text/markdown": .text, "text/html": .text, "text/csv": .text,
    "application/json": .text, "application/xml": .text,
  ]
}
