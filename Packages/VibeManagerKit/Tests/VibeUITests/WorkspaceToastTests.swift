import AppKit
import SwiftUI
import Testing

@testable import VibeUI

@MainActor
@Suite("Workspace toasts", .serialized)
struct WorkspaceToastTests {
  private struct Frames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
      value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
  }

  private final class Probe {
    var frames: [String: CGRect] = [:]
  }

  private func measured(_ name: String) -> some View {
    GeometryReader { proxy in
      Color.clear.preference(key: Frames.self, value: [name: proxy.frame(in: .named("workspace"))])
    }
  }

  private func draw(width: CGFloat, count: Int, dark: Bool) async throws -> [String: CGRect] {
    _ = NSApplication.shared
    let probe = Probe()
    let host = NSHostingView(
      rootView: Color(nsColor: .windowBackgroundColor)
        .overlay(alignment: .bottomTrailing) {
          WorkspaceToastStack {
            ForEach(0..<count, id: \.self) { index in
              WorkspaceToast(dismiss: {}) {
                Image(systemName: "exclamationmark.triangle.fill")
                  .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                  Text("#478 AIPD des connexions").font(.callout.weight(.semibold))
                  Text("Le dossier de cette session n’existe plus. Remettez-le à son emplacement.")
                    .font(.callout)
                }
              } actions: {
                ForEach(
                  Array(
                    ["Ouvrir la session", "Relancer la détection", "Changer d’agent…"].enumerated()),
                  id: \.offset
                ) { action, title in
                  Button(title) {}
                    .background(measured("\(index)-action-\(action)"))
                }
              }
              .background(measured("toast-\(index)"))
            }
          }
        }
        .coordinateSpace(name: "workspace")
        .environment(\.colorScheme, dark ? .dark : .light)
        .onPreferenceChange(Frames.self) { frames in
          MainActor.assumeIsolated { probe.frames = frames }
        })
    host.frame = CGRect(x: 0, y: 0, width: width, height: 480)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    for _ in 0..<30 {
      host.layoutSubtreeIfNeeded()
      await Task.yield()
    }
    if let folder = ProcessInfo.processInfo.environment["VIBE_TOAST_SNAPSHOTS"] {
      let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: image)
      let data = try #require(image.representation(using: .png, properties: [:]))
      try data.write(
        to: URL(fileURLWithPath: folder).appendingPathComponent(
          "toasts-\(Int(width))-\(count)-\(dark ? "dark" : "light").png"))
    }
    return probe.frames
  }

  @Test("Actions wrap inside the card without overlapping", arguments: [CGFloat(300), 640])
  func actionsFit(width: CGFloat) async throws {
    let frames = try await draw(width: width, count: 1, dark: false)
    let card = try #require(frames["toast-0"])
    #expect(card.maxX <= width && card.minX >= 0)
    #expect(abs(card.maxY - 464) < 2)
    let actions = try (0..<3).map { try #require(frames["0-action-\($0)"]) }
    for action in actions {
      #expect(card.contains(action))
    }
    for (index, action) in actions.enumerated() {
      for other in actions.dropFirst(index + 1) {
        #expect(!action.intersects(other))
      }
    }
    if width == 300 {
      #expect(Set(actions.map { $0.minY.rounded() }).count > 1)
    }
  }

  @Test("A long pile stays inside the viewport with the bottom card reachable")
  func pileIsBounded() async throws {
    let frames = try await draw(width: 640, count: 8, dark: true)
    let last = try #require(frames["toast-7"])
    #expect(last.maxY <= 480 && last.minY > 0)
    #expect(last.maxX <= 640 && last.minX > 150)
    #expect(abs(last.maxY - 464) < 2)
    let first = try #require(frames["toast-0"])
    #expect(first.minY < 0)
  }
  private struct NativeBackground: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
  }

  @Test("The empty overlay leaves the session clickable outside the cards")
  func backgroundRemainsInteractive() async {
    _ = NSApplication.shared
    let background = NSView()
    let host = NSHostingView(
      rootView: NativeBackground(view: background)
        .overlay(alignment: .bottomTrailing) {
          WorkspaceToastStack {
            WorkspaceToast(dismiss: {}) {
              Text("Notice")
            } actions: {
              Button("Action") {}
            }
          }
        })
    host.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    for _ in 0..<30 {
      host.layoutSubtreeIfNeeded()
      await Task.yield()
    }
    #expect(host.hitTest(CGPoint(x: 20, y: 240)) === background)
    let card = host.hitTest(CGPoint(x: 600, y: 40))
    #expect(card != nil && card !== background)
  }

}
