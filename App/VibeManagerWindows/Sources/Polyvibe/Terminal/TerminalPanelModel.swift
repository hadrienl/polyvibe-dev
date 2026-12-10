#if os(Linux) || os(Windows)
  import Foundation
  import Synchronization
  import VibeApplication
  import VibeTerminal
  import VibeTerminalScreen

  /// A shell in the proof window's Terminal panel (#503): the session that runs it, and the
  /// emulator its output goes through. All a native view needs that is not drawing — the view draws
  /// `screen.frame()` and hands its events to `screen`.
  ///
  /// Output is read off the main thread and handed to it in slices of 64 KiB, for 8 ms at most
  /// per turn of the main loop at the lowest priority, below drawing: a flood of output is drawn
  /// as it goes, and the window keeps answering.
  @MainActor
  final class TerminalPanelModel {
    static let sliceSize = 64 * 1024
    /// How long one turn of the main loop reads output before it draws and handles events again.
    static let turnBudget = Duration.milliseconds(8)
    /// Output read but not yet on the screen above which the reader waits for the screen, as the
    /// Mac's view paces its reading by its feeding: the session's stream then buffers, and past
    /// its bound reports what it lost, which the screen replays from the history.
    nonisolated static let backlogLimit = 8 * 1024 * 1024

    let screen: TerminalScreen
    /// Called when the screen has something new to draw.
    var requestDraw: (() -> Void)?
    /// Called on the main thread after each slice read: the automatic run's measures.
    var onSliceRead: ((_ bytes: Int, _ seconds: Double) -> Void)?
    /// Called once all the output received so far is on the screen.
    var onCaughtUp: (() -> Void)?
    /// Called when the screen fell behind, lost output, and was drawn again from the history.
    var onReplay: ((_ droppedBytes: Int) -> Void)?
    private(set) var hasExited = false

    private let inbox = Inbox()
    private var pending: [UInt8] = []
    private var pendingStart = 0

    /// Whether output received is still waiting to reach the screen.
    var isBehind: Bool { pendingStart < pending.count }
    private var draining = false
    private let commands: AsyncStream<Command>.Continuation
    private let commandStream: AsyncStream<Command>
    private(set) var isStarted = false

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
        /// Bytes handed over and not yet fed to the screen.
        var backlog = 0
        /// The output was lost: the screen starts over from `bytes`, the history.
        var replay: Int?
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
    #if os(Windows)
      /// Windows PowerShell, which Windows' own terminal opens, without its banner.
      static let shellInSystemFolder = #"System32\WindowsPowerShell\v1.0\powershell.exe"#
    #else
      /// The shell when `SHELL` names none, as login does.
      static let fallbackShell = "/bin/bash"
    #endif

    /// The user's shell and the folder it starts in, as a new terminal opens them.
    private static func shell(
      in environment: [String: String]
    ) -> (executable: URL, arguments: [String], home: URL) {
      #if os(Windows)
        let root = environment["SystemRoot"] ?? #"C:\Windows"#
        let home = environment["USERPROFILE"] ?? FileManager.default.currentDirectoryPath
        return (
          URL(fileURLWithPath: root + #"\"# + shellInSystemFolder), ["-NoLogo"],
          URL(fileURLWithPath: home)
        )
      #else
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? fallbackShell
        let home = environment["HOME"] ?? FileManager.default.currentDirectoryPath
        return (URL(fileURLWithPath: shell), [], URL(fileURLWithPath: home))
      #endif
    }

    func start(input: String?) {
      guard !isStarted else { return }
      isStarted = true
      let size = TerminalSize(columns: screen.terminal.cols, rows: screen.terminal.rows)
      let shell = Self.shell(in: ProcessInfo.processInfo.environment)
      let spec = TerminalSpec(
        executableURL: shell.executable,
        arguments: shell.arguments,
        workingDirectoryURL: shell.home,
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
        var replayed: Int?
        while true {
          let attachment = await session.attach()
          Self.deliver(attachment.history.bytes, to: inbox, model: self, replay: replayed)
          replayed = nil
          for await event in attachment.events {
            switch event {
            case .output(let bytes):
              Self.deliver(bytes, to: inbox, model: self)
              while inbox.withLock({ $0.backlog }) > Self.backlogLimit {
                try? await Task.sleep(for: .milliseconds(5))
              }
            case .outputDropped(let byteCount):
              // Fallen behind: the screen is drawn again from the history, as on the Mac.
              replayed = byteCount
            case .stateChanged(.exited), .stateChanged(.terminated), .stateChanged(.failed):
              inbox.withLock { $0.exited = true }
              Self.deliver([], to: inbox, model: self)
            default:
              break
            }
            if replayed != nil { break }
          }
          guard replayed != nil else { return }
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
      _ bytes: [UInt8], to inbox: Inbox, model: TerminalPanelModel?, replay: Int? = nil
    ) {
      let wake = inbox.withLock { inbox -> Bool in
        if let replay {
          inbox.bytes = bytes
          inbox.backlog = bytes.count
          inbox.replay = replay
        } else {
          inbox.bytes.append(contentsOf: bytes)
          inbox.backlog += bytes.count
        }
        guard !inbox.wakeScheduled else { return false }
        inbox.wakeScheduled = true
        return true
      }
      guard wake, let model else { return }
      NativeHooks.postToMain { [weak model] in model?.takeInbox() }
    }

    private func takeInbox() {
      let (bytes, exited, replay) = inbox.withLock { inbox -> ([UInt8], Bool, Int?) in
        inbox.wakeScheduled = false
        defer {
          inbox.bytes.removeAll(keepingCapacity: true)
          inbox.replay = nil
        }
        return (inbox.bytes, inbox.exited, inbox.replay)
      }
      if exited { hasExited = true }
      if let replay {
        pending.removeAll(keepingCapacity: true)
        pendingStart = 0
        screen.reset()
        onReplay?(replay)
      }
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
        onCaughtUp?()
        return
      }
      draining = true
      // Slices until the turn has taken its budget: the emulator's speed when output floods, and
      // the main loop back between turns to draw and to answer.
      let turnBegan = ContinuousClock.now
      repeat {
        let end = min(pendingStart + Self.sliceSize, pending.count)
        let began = ContinuousClock.now
        screen.feed(pending[pendingStart..<end])
        onSliceRead?(end - pendingStart, (ContinuousClock.now - began).seconds)
        let fed = end - pendingStart
        pendingStart = end
        inbox.withLock { $0.backlog = max(0, $0.backlog - fed) }
      } while pendingStart < pending.count && ContinuousClock.now - turnBegan < Self.turnBudget
      // What was fed is let go of, so that a long flood does not keep it all.
      if pendingStart >= 4 * Self.sliceSize {
        pending.removeFirst(pendingStart)
        pendingStart = 0
      }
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
