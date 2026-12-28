import SwiftCrossUI
import Testing

@testable import Polyvibe

#if os(Windows)
  import WinSDK
#endif

/// What a view observes keeps one publisher: a new one at each reading is never let go of, and
/// holds a handle on Windows (#905).
@Suite("Publishers of the observed objects", .serialized)
@MainActor
struct StatePublisherTests {
  @Test func onePublisherEach() {
    let objects: [any SwiftCrossUI.ObservableObject] = [
      ModelMirror { 1 }, EditorRoom(), EditorGrowth(), BarFitting(), WebPanelEditing(),
      AvatarSlot(), ProofSessions(), ProofSelection(session: nil),
      SettingsPresence.shared,
    ]
    for object in objects {
      let (first, second) = (object.didChange, object.didChange)
      #expect(first === second, "\(type(of: object))")
    }
  }

  @Test func changesArePublished() {
    let room = EditorRoom()
    var changes = 0
    let observation = room.didChange.observe { changes += 1 }
    room.show(4)
    room.show(4)
    room.show(0)
    #expect(changes == 2)
    observation.cancel()
  }

  #if os(Windows)
    /// A view's `@State` is made again each time the view around it is laid out.
    @Test func statesLeaveNoHandle() {
      let mirror = ModelMirror { 1 }
      func handles() -> Int {
        var count: DWORD = 0
        #expect(GetProcessHandleCount(GetCurrentProcess(), &count))
        return Int(count)
      }
      let before = handles()
      for _ in 0..<5_000 { _ = SwiftCrossUI.State(wrappedValue: mirror) }
      // The other suites run at the same time, and open a few of their own.
      #expect(handles() - before < 1_000)
    }
  #endif
}
