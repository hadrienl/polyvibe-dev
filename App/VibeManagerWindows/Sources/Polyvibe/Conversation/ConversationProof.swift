#if os(Linux) || os(Windows)
  import Foundation
  import VibeConversationDocument

  /// The conversation's run for the interface proof (#495): `POLYVIBE_CONVERSATION_REPORT=<file>`
  /// has the window show a made-up conversation (`ConversationSample`) of
  /// `POLYVIBE_CONVERSATION_MESSAGES` entries, 2,000 by default, instead of the session selected,
  /// and write how long it took: the model read, its page written into the native view, the view
  /// idle again — drawn — and a page of earlier messages added above. Nothing happens without the
  /// variable.
  @MainActor
  struct ConversationProof {
    private struct Content: Encodable {
      var messages: Int
      var blocks: Int
      var shownBlocks: Int
      var readMilliseconds: Double
      var writtenMilliseconds: Double
      var idleMilliseconds: Double
      var earlierMilliseconds: Double
      var shownAfterEarlier: Int
    }

    private let url: URL
    private let count: Int

    init?(environment: [String: String]) {
      guard let path = environment["POLYVIBE_CONVERSATION_REPORT"], !path.isEmpty else {
        return nil
      }
      url = URL(fileURLWithPath: path)
      count = environment["POLYVIBE_CONVERSATION_MESSAGES"].flatMap(Int.init) ?? 2_000
    }

    func run(on screen: ConversationScreen) {
      // The native view made first: its making is not the conversation's writing.
      _ = screen.native
      let clock = ContinuousClock()
      let start = clock.now
      let model = ConversationSample.model(count: count)
      let read = clock.now
      screen.reader.show(model)
      let written = clock.now
      let url = url
      let count = count
      NativeHooks.postToMain {
        let idle = clock.now
        let shown = screen.reader.shown.count
        screen.reader.showEarlier()
        let earlier = clock.now
        let content = Content(
          messages: count, blocks: model.blocks.count, shownBlocks: shown,
          readMilliseconds: Self.milliseconds(read - start),
          writtenMilliseconds: Self.milliseconds(written - read),
          idleMilliseconds: Self.milliseconds(idle - written),
          earlierMilliseconds: Self.milliseconds(earlier - idle),
          shownAfterEarlier: screen.reader.shown.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(content).write(to: url, options: .atomic)
      }
    }

    private static func milliseconds(_ duration: Duration) -> Double {
      let parts = duration.components
      return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }
  }
#endif
