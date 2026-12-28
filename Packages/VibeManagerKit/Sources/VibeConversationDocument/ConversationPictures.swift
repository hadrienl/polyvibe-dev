import Foundation
import VibeApplication

/// The images joined to the messages on Windows and Linux (#913), as the Mac's `AttachmentPreviews`
/// reads them (#209): decoded away from the main actor, two at a time, to the size they are shown
/// at. An image a transcript holds is read again from its line. Kept while its message is on the
/// page, no longer.
@MainActor
public final class ConversationPictures {
  public struct Picture: Equatable, Sendable {
    /// Written by the application, whatever the image was.
    public var png: Data
    /// In pixels.
    public var width: Int
    public var height: Int
    /// The same, on disk, for a view that only reads files.
    public var file: URL?
  }

  public enum State: Equatable, Sendable {
    case loading
    case shown(Picture)
    /// Gone, or not an image: its name alone is shown.
    case missing
  }

  /// Decodes an image and writes it again as a PNG, its longer side no more than asked.
  public typealias Encode = @Sendable (Data, Int) throws -> Data

  /// How tall an image is in the conversation, in points, and how wide a panorama is.
  public nonisolated static let height = 120.0
  public nonisolated static let maximumWidth = 360.0
  /// Of a thumbnail, in pixels: for a screen at twice the points.
  nonisolated static let maximumSide = 720
  /// Of the copy a click opens.
  nonisolated static let fullSide = 4_096
  /// A larger file is not read.
  nonisolated static let maximumBytes = 64 << 20

  /// The state of an image changed: by the key `key(of:)` gives.
  public var changed: (String) -> Void = { _ in }

  private let encode: Encode
  private let folder: URL
  private let writesFiles: Bool
  private var states: [String: State] = [:]
  private var waiting: [(key: String, attachment: MessageAttachment)] = []
  private var loading = 0

  /// - Parameters:
  ///   - folder: where the copies are written, the application's alone: what a run before left there
  ///     is removed.
  ///   - writesFiles: whether each thumbnail is written too.
  public init(
    folder: URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("PolyvibePictures-\(UUID().uuidString)", isDirectory: true),
    writesFiles: Bool = false, encode: @escaping Encode
  ) {
    self.folder = folder
    self.writesFiles = writesFiles
    self.encode = encode
    try? FileManager.default.removeItem(at: folder)
  }

  /// A file's is its message's too: an image made again at the same path is read again.
  public nonisolated static func key(of attachment: MessageAttachment) -> String {
    func embedded(_ image: EmbeddedImage) -> String {
      "embedded:\(image.line.file.path):\(image.line.offset):\(image.index)"
    }
    switch attachment.source {
    case .file(let url): return "file:\(attachment.id):\(url.path)"
    case .embedded(let image): return embedded(image)
    case .fileWithEmbedded(let url, let image): return "file:\(url.path)|\(embedded(image))"
    case .missing: return "missing"
    }
  }

  /// What is known of an image, whose reading starts when nothing is.
  public func state(of attachment: MessageAttachment) -> State {
    let key = Self.key(of: attachment)
    if let state = states[key] { return state }
    guard attachment.kind == .image, attachment.source != .missing else { return .missing }
    states[key] = .loading
    waiting.append((key, attachment))
    loadNext()
    return .loading
  }

  /// Forgets the images of messages no longer on the page.
  public func keep(_ attachments: [MessageAttachment]) {
    let kept = Set(attachments.map(Self.key(of:)))
    waiting.removeAll { !kept.contains($0.key) }
    for (key, state) in states where !kept.contains(key) {
      states[key] = nil
      if case .shown(let picture) = state, let file = picture.file {
        try? FileManager.default.removeItem(at: file)
      }
    }
  }

  private func loadNext() {
    while loading < 2, !waiting.isEmpty {
      let (key, attachment) = waiting.removeFirst()
      loading += 1
      let encode = self.encode
      let file =
        writesFiles ? folder.appendingPathComponent(UUID().uuidString + ".png") : nil
      Task { [weak self] in
        let picture = await Task.detached(priority: .utility) {
          Self.read(attachment, side: Self.maximumSide, encode: encode, into: file)
        }.value
        guard let self else { return }
        self.loading -= 1
        // Its message may have left the page meanwhile.
        if self.states[key] != nil {
          self.states[key] = picture.map { .shown($0) } ?? .missing
          self.changed(key)
        } else if let file = picture?.file {
          try? FileManager.default.removeItem(at: file)
        }
        self.loadNext()
      }
    }
  }

  /// A copy of an image at its full size, written by the application, for a click to open: never the
  /// file a transcript names (ADR 0025).
  public func copy(of attachment: MessageAttachment) async -> URL? {
    let encode = self.encode
    let file = folder.appendingPathComponent(UUID().uuidString + ".png")
    return await Task.detached(priority: .userInitiated) {
      Self.read(attachment, side: Self.fullSide, encode: encode, into: file)?.file
    }.value
  }

  private nonisolated static func read(
    _ attachment: MessageAttachment, side: Int, encode: Encode, into file: URL?
  ) -> Picture? {
    guard let bytes = Self.bytes(of: attachment), let png = try? encode(bytes, side),
      let (width, height) = Self.size(ofPNG: png)
    else { return nil }
    var picture = Picture(png: png, width: width, height: height, file: nil)
    guard let file else { return picture }
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try png.write(to: file)
    } catch { return nil }
    picture.file = file
    return picture
  }

  /// The file's own bytes, or those the transcript holds when it is gone.
  private nonisolated static func bytes(of attachment: MessageAttachment) -> Data? {
    if let file = attachment.file, let data = contents(of: file) { return data }
    guard let image = attachment.embeddedImage, image.estimatedByteCount <= maximumBytes else {
      return nil
    }
    return image.readBase64().flatMap {
      Data(base64Encoded: $0, options: .ignoreUnknownCharacters)
    }
  }

  /// A regular file's bytes, a link followed first: neither a pipe, which would never end, nor more
  /// than the limit, whatever the file says of its size.
  nonisolated static func contents(of file: URL, limit: Int = maximumBytes) -> Data? {
    guard !isOnNetwork(file.path) else { return nil }
    let resolved = file.resolvingSymlinksInPath()
    guard !isOnNetwork(resolved.path), AttachmentOpening.canPreview(resolved),
      let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let handle = try? FileHandle(forReadingFrom: resolved)
    else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else {
      return nil
    }
    return data
  }

  /// `\\server\share`: Windows signs in to the server to look at such a file.
  nonisolated static func isOnNetwork(_ path: String) -> Bool {
    path.replacingOccurrences(of: "\\", with: "/").hasPrefix("//")
  }

  /// The size a PNG says in its header.
  nonisolated static func size(ofPNG data: Data) -> (width: Int, height: Int)? {
    let bytes = [UInt8](data.prefix(24))
    guard bytes.count == 24, bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
    func number(_ start: Int) -> Int { bytes[start..<start + 4].reduce(0) { $0 << 8 | Int($1) } }
    let (width, height) = (number(16), number(20))
    return width > 0 && height > 0 ? (width, height) : nil
  }

  /// The size of an image in the conversation, in points: the room kept for it while it is read.
  public nonisolated static func shownSize(of state: State) -> (width: Double, height: Double) {
    guard case .shown(let picture) = state else { return (160, height) }
    let (wide, tall) = (Double(picture.width), Double(picture.height))
    let scale = min(height / tall, maximumWidth / wide, 1)
    return (max(wide * scale, 1), max(tall * scale, 1))
  }
}

extension ConversationTextBlock {
  /// The images its message came with.
  public var pictures: [MessageAttachment] {
    paragraphs.compactMap(\.attachment).filter { $0.kind == .image }
  }
}
