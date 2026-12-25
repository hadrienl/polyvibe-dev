import VibeApplication

// Bounded replay buffer. Output is kept as the blocks in which it was read so that trimming
// drops whole blocks from the front instead of copying megabytes on every append.
struct TerminalHistory {
  private struct Block {
    let bytes: [UInt8]
    let newlineCount: Int
  }

  private let limits: TerminalScrollbackLimits
  private var blocks: [Block] = []
  private var head = 0
  private var byteCount = 0
  private var newlineCount = 0
  private(set) var droppedByteCount = 0
  /// Every byte ever appended, trimmed or not: where the stream stands (#248). Bytes lost before
  /// they reached this buffer are not counted — nobody was shown them.
  private(set) var appendedByteCount = 0
  /// The sizes the output was written for (#853), those of the output trimmed since but the last.
  private var sizes: [TerminalHistorySize] = []

  init(limits: TerminalScrollbackLimits) {
    self.limits = limits
  }

  var snapshot: TerminalHistorySnapshot {
    var bytes = [UInt8]()
    bytes.reserveCapacity(byteCount)
    for block in blocks[head...] {
      bytes.append(contentsOf: block.bytes)
    }
    return TerminalHistorySnapshot(
      bytes: bytes, droppedByteCount: droppedByteCount,
      startOffset: appendedByteCount - bytes.count, sizes: sizes)
  }

  /// The terminal has this size from here on.
  mutating func note(_ size: TerminalSize) {
    guard size.isUsable, sizes.last?.size != size else { return }
    // Nothing was written for the size before: it was passed through, as while a window is dragged.
    if sizes.last?.offset == appendedByteCount { sizes.removeLast() }
    guard sizes.last?.size != size else { return }
    sizes.append(TerminalHistorySize(offset: appendedByteCount, size: size))
    if sizes.count > TerminalHistorySizes.maximumCount { forgetBriefestSize() }
  }

  /// Lets go of the size the least was written for, which goes on at the one before: a window
  /// dragged for long passes through many, and the first is that of all that came before.
  private mutating func forgetBriefestSize() {
    guard
      let index = (1..<(sizes.count - 1)).min(by: {
        sizes[$0 + 1].offset - sizes[$0].offset < sizes[$1 + 1].offset - sizes[$1].offset
      })
    else { return }
    sizes.remove(at: index)
  }

  /// The sizes another buffer noted of the same stream, before this one followed it. The size this
  /// one was last given goes on from here.
  mutating func adopt(_ earlier: [TerminalHistorySize]) {
    let current = sizes.last?.size
    sizes = earlier.suffix(TerminalHistorySizes.maximumCount).filter {
      $0.size.isUsable && $0.offset <= appendedByteCount
    }
    if let current { note(current) }
  }

  private mutating func forgetTrimmedSizes() {
    let start = appendedByteCount - byteCount
    while sizes.count > 1, sizes[1].offset <= start { sizes.removeFirst() }
  }

  /// Memory held by the blocks still in the history, which the budget only bounds while each block
  /// is stored at its own size.
  var storageByteCount: Int {
    blocks[head...].reduce(0) { $0 + $1.bytes.capacity }
  }

  /// Output that never reached this buffer at all — trimmed from another one before it was copied
  /// here — still counts as lost, and the snapshot has to say so.
  mutating func noteDropped(_ byteCount: Int) {
    droppedByteCount += max(0, byteCount)
  }

  /// Output the stream had delivered, and trimmed, before this buffer started following it — the
  /// history of the host a relaunched application takes back (#367). Unlike a loss on the way,
  /// those bytes were passed: they move where the stream stands, as a trim of this buffer would.
  mutating func noteSkipped(_ byteCount: Int) {
    let skipped = max(0, byteCount)
    appendedByteCount += skipped
    droppedByteCount += skipped
  }

  @discardableResult
  mutating func append(_ bytes: [UInt8]) -> Int {
    guard !bytes.isEmpty else { return 0 }

    let newlines = bytes.reduce(into: 0) { total, byte in
      if byte == UInt8(ascii: "\n") { total += 1 }
    }
    // The budget counts bytes, not the storage behind them: a block kept with a buffer sized for a
    // much larger read would let the history weigh many times its limit.
    let stored =
      bytes.capacity > 2 * bytes.count ? bytes.withUnsafeBufferPointer(Array.init) : bytes
    blocks.append(Block(bytes: stored, newlineCount: newlines))
    byteCount += bytes.count
    newlineCount += newlines
    appendedByteCount += bytes.count

    let droppedNow = trim()
    droppedByteCount += droppedNow
    if droppedNow > 0 { forgetTrimmedSizes() }
    compactIfNeeded()
    return droppedNow
  }

  private mutating func trim() -> Int {
    var dropped = 0
    // The most recent block is never dropped: it holds what the user is looking at, even when a
    // single unterminated line is larger than the byte budget on its own.
    while head < blocks.count - 1,
      byteCount > limits.maximumByteCount || newlineCount > limits.maximumLineCount
    {
      let block = blocks[head]
      byteCount -= block.bytes.count
      newlineCount -= block.newlineCount
      dropped += block.bytes.count
      blocks[head] = Block(bytes: [], newlineCount: 0)
      head += 1
    }
    return dropped
  }

  private mutating func compactIfNeeded() {
    guard head > 128 else { return }
    blocks.removeFirst(head)
    head = 0
  }
}
