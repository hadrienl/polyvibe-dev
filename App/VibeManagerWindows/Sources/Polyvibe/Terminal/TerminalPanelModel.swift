#if os(Linux)
  import Foundation
  import Synchronization
  import VibeApplication
  import VibeTerminal
  import VibeTerminalScreen

  /// A shell in the proof window's Terminal panel (#503): the session that runs it, and the
  /// emulator its output goes through. All a native view needs that is not drawing — the view draws
  /// `screen.frame()` and hands its events to `screen`.
  ///
  /// Output is read off the main thread and handed to it in slices of 64 KiB, each one followed by
  /// a turn of the main loop at the lowest priority, below drawing: a flood of output is drawn as
  /// it goes, and the window keeps answering.
  @MainActor
  final class TerminalPanelModel {
    static let sliceSize = 64 * 1024

    let screen: TerminalScreen
    /// Called when the screen has something new to draw.
    var requestDraw: (() -> Void)?
    /// Called on the main thread after each slice read: the automatic run's measures.
    var onSliceRead: ((_ bytes: Int, _ seconds: Double) -> Void)?
    private(set) var hasExited = false

    private let inbox = Inbox()
    private var pending: [UInt8] = []
    private var pendingStart = 0
    private var draining = false
    private let commands: AsyncStream<Command>.Continuation
    private let commandStream: AsyncStream<Command>
    private var started = false

    private enum Command: Sendable {
      case write([UInt8])
      case resize(TerminalSize)
    }

    /// What the reading task has handed over and the main thread not yet taken.
    private final class Inbox: Sendable {
      struct State {
        var bytes: [UInt8] = []
        var exited = false
        var wakeScheduled = false
      }
      let state = Mutex(State())
      func withLock<Result>(_ body: (inout State) -> Result) -> Result {
        state.withLock { body(&$0) }
      }
    }

    init(palette: TerminalPalette) {
      screen = TerminalScreen(columns: 80, rows: 24, scrollback: 10_000, palette: palette)
      (commandStream, commands) = AsyncStream.makeStream(of: Command.self)
      screen.onSend = { [weak self] bytes, _ in self?.commands.yield(.write(bytes)) }
    }

    /// Starts the user's shell at the screen's size, `input` typed into it once it runs.
    /// The shell when `SHELL` names none, as login does.
    static let fallbackShell = "/bin/bash"

    func start(input: String?) {
      guard !started else { return }
      started = true
      let size = TerminalSize(columns: screen.terminal.cols, rows: screen.terminal.rows)
      let environment = ProcessInfo.processInfo.environment
      let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? Self.fallbackShell
      let home = environment["HOME"] ?? FileManager.default.currentDirectoryPath
      let spec = TerminalSpec(
        executableURL: URL(fileURLWithPath: shell),
        workingDirectoryURL: URL(fileURLWithPath: home),
        initialSize: size,
        initialInput: input,
        role: .agent)
      let session: PTYTerminalSession
      do {
        session = try PTYTerminalSession.start(id: TerminalID(), spec: spec)
      } catch {
        proofLog("terminal: the shell did not start: \(error)")
        hasExited = true
        return
      }
      let commandStream = commandStream
      Task.detached {
        for await command in commandStream {
          switch command {
          case .write(let bytes): await session.write(bytes)
          case .resize(let size): await session.resize(to: size)
          }
        }
      }
      let inbox = inbox
      Task.detached { [weak self] in
        let attachment = await session.attach()
        Self.deliver(attachment.history.bytes, to: inbox, model: self)
        for await event in attachment.events {
          switch event {
          case .output(let bytes):
            Self.deliver(bytes, to: inbox, model: self)
          case .stateChanged(.exited), .stateChanged(.terminated), .stateChanged(.failed):
            inbox.withLock { $0.exited = true }
            Self.deliver([], to: inbox, model: self)
          default:
            break
          }
        }
      }
    }

    /// The view's size in cells changed.
    func resize(columns: Int, rows: Int) {
      guard columns > 0, rows > 0,
        columns != screen.terminal.cols || rows != screen.terminal.rows
      else { return }
      screen.resize(columns: columns, rows: rows)
      commands.yield(.resize(TerminalSize(columns: columns, rows: rows)))
      requestDraw?()
    }

    func stop() {
      commands.finish()
    }

    // MARK: Output, off the main thread then on it

    private nonisolated static func deliver(
      _ bytes: [UInt8], to inbox: Inbox, model: TerminalPanelModel?
    ) {
      let wake = inbox.withLock { inbox -> Bool in
        inbox.bytes.append(contentsOf: bytes)
        guard !inbox.wakeScheduled else { return false }
        inbox.wakeScheduled = true
        return true
      }
      guard wake, let model else { return }
      NativeHooks.postToMain { [weak model] in model?.takeInbox() }
    }

    private func takeInbox() {
      let (bytes, exited) = inbox.withLock { inbox -> ([UInt8], Bool) in
        inbox.wakeScheduled = false
        defer { inbox.bytes.removeAll(keepingCapacity: true) }
        return (inbox.bytes, inbox.exited)
      }
      if exited { hasExited = true }
      pending.append(contentsOf: bytes)
      if !draining { drain() }
    }

    /// Reads one slice, has it drawn, and comes back for the next once the main loop has drawn
    /// and handled its events.
    private func drain() {
      guard pendingStart < pending.count else {
        pending.removeAll(keepingCapacity: true)
        pendingStart = 0
        draining = false
        return
      }
      draining = true
      let end = min(pendingStart + Self.sliceSize, pending.count)
      let began = ContinuousClock.now
      screen.feed(pending[pendingStart..<end])
      let elapsed = ContinuousClock.now - began
      onSliceRead?(end - pendingStart, elapsed.seconds)
      pendingStart = end
      requestDraw?()
      NativeHooks.afterIdle { [weak self] in self?.drain() }
    }
  }

  extension Duration {
    var seconds: Double {
      Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
  }
#endif
