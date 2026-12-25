import Foundation
import Testing

@testable import VibeTerminal

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

@Suite struct ApplicationInstanceLockTests {
  private func location() -> TerminalHostLocation {
    TerminalHostLocation(
      dataDirectory: FileManager.default.temporaryDirectory
        .appendingPathComponent("lock-\(UUID().uuidString)", isDirectory: true))
  }

  @Test func aSecondApplicationOnTheSameDataIsRefusedAndToldWhoHoldsIt() throws {
    let location = location()
    defer { try? FileManager.default.removeItem(at: location.directory) }
    guard case .acquired(let first) = ApplicationInstanceLock.acquire(at: location) else {
      Issue.record("The first application should take the lock.")
      return
    }
    guard case .held(let holder) = ApplicationInstanceLock.acquire(at: location) else {
      Issue.record("The second application should be refused.")
      return
    }
    #expect(holder == currentProcessIdentifier)
    withExtendedLifetime(first) {}
  }

  @Test func theLockIsTakenAgainOnceItsHolderIsGone() throws {
    let location = location()
    defer { try? FileManager.default.removeItem(at: location.directory) }
    var first = ApplicationInstanceLock.acquire(at: location)
    #expect({ if case .acquired = first { true } else { false } }())
    first = nil
    guard case .acquired = ApplicationInstanceLock.acquire(at: location) else {
      Issue.record("A released lock should be taken again.")
      return
    }
  }

  #if !os(Windows)
    /// What a child started during the release does until its `exec`, held here for as long as the
    /// test needs it (#869).
    @Test func aCopyOfTheDescriptorInAChildDoesNotKeepTheLock() throws {
      let location = location()
      defer { try? FileManager.default.removeItem(at: location.directory) }
      var first = ApplicationInstanceLock.acquire(at: location)
      let descriptor: Int32? =
        if case .acquired(let lock) = first { lock.lock.descriptor } else { nil }
      let child = Process()
      child.executableURL = URL(fileURLWithPath: "/bin/sleep")
      child.arguments = ["60"]
      child.standardInput = FileHandle(
        fileDescriptor: try #require(descriptor), closeOnDealloc: false)
      try child.run()
      // Not `terminate()`: on Linux the child inherits a mask that holds SIGTERM back.
      defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }

      first = nil
      guard case .acquired(let second) = ApplicationInstanceLock.acquire(at: location) else {
        Issue.record("A released lock should be taken again, whatever a child still has open.")
        return
      }

      kill(child.processIdentifier, SIGKILL)
      child.waitUntilExit()
      guard case .held = ApplicationInstanceLock.acquire(at: location) else {
        Issue.record("The end of that child should not take the lock from its new holder.")
        return
      }
      withExtendedLifetime(second) {}
    }
  #endif

  @Test func anotherDataDirectoryIsNotHeldBack() throws {
    let one = location()
    let other = location()
    defer {
      try? FileManager.default.removeItem(at: one.directory)
      try? FileManager.default.removeItem(at: other.directory)
    }
    let first = ApplicationInstanceLock.acquire(at: one)
    guard case .acquired = ApplicationInstanceLock.acquire(at: other) else {
      Issue.record("Another data directory should have its own lock.")
      return
    }
    withExtendedLifetime(first) {}
  }
}
