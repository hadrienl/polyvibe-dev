import Foundation
import Testing
import VibePersistence

@Suite("The main window's frame, kept between launches (#493)")
struct WindowFrameStoreTests {
  private static func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeWindowFrame-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  @Test("A frame written is read back, maximized or not, with or without a position")
  func roundTrip() throws {
    let folder = try Self.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = FileWindowFrameStore(directory: folder)
    #expect(store.read() == nil)

    let placed = WindowFrame(x: -1_200, y: 40, width: 1_180, height: 760, isMaximized: true)
    store.write(placed)
    #expect(store.read() == placed)

    let sized = WindowFrame(width: 900, height: 640)
    store.write(sized)
    #expect(FileWindowFrameStore(directory: folder).read() == sized)
  }

  @Test("A file that does not hold a frame a window can take is not restored")
  func unusable() throws {
    let folder = try Self.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = FileWindowFrameStore(directory: folder)

    try Data("not json".utf8).write(to: store.url)
    #expect(store.read() == nil)

    store.write(WindowFrame(width: 12, height: 640))
    #expect(store.read() == nil)

    store.write(WindowFrame(x: 99_999, y: 10, width: 800, height: 600))
    #expect(store.read() == WindowFrame(width: 800, height: 600))
  }
}
