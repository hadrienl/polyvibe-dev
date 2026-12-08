import Foundation
import Testing

@testable import VibeProcess

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// What the kernel says of a process, read the same way on every platform (#485).
@Suite("Process introspection")
struct ProcessIntrospectionTests {
  private var current: pid_t {
    #if os(Windows)
      pid_t(bitPattern: GetCurrentProcessId())
    #else
      getpid()
    #endif
  }

  @Test("This process names its parent, and started a moment ago")
  func ancestry() throws {
    let entry = try #require(ProcessAncestry.entry(of: current))

    #expect(entry.processIdentifier == current)
    #if os(Windows)
      #expect(entry.parentProcessIdentifier > 0)
    #else
      #expect(entry.parentProcessIdentifier == getppid())
    #endif
    #expect(entry.startMicroseconds < 1_000_000)
    let start = Double(entry.startSeconds) + Double(entry.startMicroseconds) / 1e6
    let now = Date().timeIntervalSince1970
    // Linux counts the start from the boot time in whole seconds: a second either way.
    #expect(start <= now + 2)
    #expect(start > now - 24 * 3600)
    #expect(ProcessAncestry.lineage(of: current).first == entry)
  }

  @Test("A process that is not there has no entry")
  func missing() {
    #expect(ProcessAncestry.entry(of: 0) == nil)
    #expect(ProcessAncestry.entry(of: -1) == nil)
    #expect(ProcessAncestry.lineage(of: 0).isEmpty)
  }

  @Test("This process's memory and CPU time are read")
  func metrics() throws {
    let footprint = try #require(ProcessMetrics.physicalFootprint())
    #expect(footprint > 0)
    var sum: UInt64 = 0
    for value in 0..<5_000_000 { sum &+= UInt64(value) &* 31 }
    #expect(sum != 1)
    #expect(ProcessMetrics.cpuTime() > .zero)
    let measured = try #require(ProcessMetrics.cpuTime(of: current))
    #expect(measured > .zero)
  }
}
