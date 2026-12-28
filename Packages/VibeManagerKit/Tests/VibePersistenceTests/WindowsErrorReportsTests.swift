import Foundation
import Testing
import VibeApplication

@testable import VibePersistence

/// Windows' own events about a crash (#905), as `wevtutil` prints them, one after another.
@Suite("Windows' errors in the diagnostics export")
struct WindowsErrorReportsTests {
  /// A crash as Windows 11 writes it, its fields named; the same as earlier versions do; what
  /// Windows Error Reporting adds; and another application's.
  private static let events = #"""
    <Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'><System><Provider Name='Application Error' Guid='{a0e9b465-b939-57d7-b27d-95d8e925ff57}'/><EventID>1000</EventID><TimeCreated SystemTime='2026-12-27T09:12:33.1234567Z'/><Computer>ALICE-PC</Computer><Security UserID='S-1-5-21-1-2-3-1001'/></System><EventData><Data Name='AppName'>Polyvibe.exe</Data><Data Name='AppVersion'>2.0.0.3092</Data><Data Name='AppTimeStamp'>694e0000</Data><Data Name='ModuleName'>swiftCore.dll</Data><Data Name='ModuleVersion'>0.0.0.0</Data><Data Name='ModuleTimeStamp'>690a0000</Data><Data Name='ExceptionCode'>c000001d</Data><Data Name='FaultingOffset'>00000000001a2b3c</Data><Data Name='ProcessId'>0x1f40</Data><Data Name='AppPath'>C:\Users\alice\AppData\Local\Programs\Polyvibe\Polyvibe.exe</Data><Data Name='ModulePath'>C:\Users\alice\Client Project\swiftCore.dll</Data></EventData></Event>
    <Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'><System><Provider Name='Application Error'/><EventID Qualifiers='0'>1000</EventID><TimeCreated SystemTime='2026-12-26T08:00:00.000000000Z'/><Computer>ALICE-PC</Computer></System><EventData><Data>polyvibe.exe</Data><Data>2.0.0.3092</Data><Data>694e0000</Data><Data>Microsoft.UI.Xaml.dll</Data><Data>3.1.5.0</Data><Data>660a0000</Data><Data>c000027b</Data><Data>0000000000008a1c</Data><Data>1b2c</Data><Data>01dc7</Data><Data>C:\Users\alice\Polyvibe.exe</Data></EventData></Event>
    <Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'><System><Provider Name='Windows Error Reporting'/><EventID Qualifiers='0'>1001</EventID><TimeCreated SystemTime='2026-12-26T08:00:05.000000000Z'/></System><EventData><Data></Data><Data>0</Data><Data>APPCRASH</Data><Data>Not available</Data><Data>0</Data><Data>Polyvibe.exe</Data><Data>2.0.0.3092</Data><Data>694e0000</Data><Data>Microsoft.UI.Xaml.dll</Data><Data>3.1.5.0</Data><Data>660a0000</Data><Data>c000027b</Data><Data>0000000000008a1c</Data><Data/><Data/><Data>\\?\C:\Users\alice\AppData\Local\Temp\WER.tmp</Data></EventData></Event>
    <Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'><System><Provider Name='Application Error'/><EventID>1000</EventID><TimeCreated SystemTime='2026-12-25T08:00:00Z'/></System><EventData><Data Name='AppName'>secret-tool.exe</Data><Data Name='ModuleName'>secret.dll</Data></EventData></Event>
    """#

  private static func utf16(_ text: String, mark: Bool) -> Data {
    Data((mark ? [0xFF, 0xFE] : []) + text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
  }

  @Test("Each crash says its module, its code and its offset, whatever its encoding")
  func crashes() {
    for output in [
      Data(Self.events.utf8), Self.utf16(Self.events, mark: true),
      Self.utf16(Self.events, mark: false),
    ] {
      let attachment = WindowsErrorReports.attachment(events: output)
      let text = String(decoding: attachment.contents, as: UTF8.self)
      #expect(attachment.name == "windows-errors.txt")
      #expect(text.components(separatedBy: "Date: ").count == 4)
      #expect(text.contains("Date: 2026-12-27T09:12:33.1234567Z\nEvent: 1000\n"))
      #expect(text.contains("ModuleName: swiftCore.dll"))
      #expect(text.contains("ExceptionCode: c000001d\nFaultingOffset: 00000000001a2b3c"))
      #expect(text.contains("ModuleName: Microsoft.UI.Xaml.dll"))
      #expect(text.contains("ExceptionCode: c000027b"))
      #expect(text.contains("EventName: APPCRASH"))
    }
  }

  @Test("No path, account, computer nor other application goes with them")
  func nothingPersonal() {
    let attachment = WindowsErrorReports.attachment(events: Data(Self.events.utf8))
    let text = String(decoding: attachment.contents, as: UTF8.self).lowercased()
    for secret in ["alice", "client", "project", "users", "s-1-5", "secret", "\\", "wer.tmp"] {
      #expect(!text.contains(secret), "\(secret) survived")
    }
    // A field that holds what it should not is said to be left out.
    let odd = Self.events.replacingOccurrences(of: "swiftCore.dll", with: #"C:\Users\alice\a.dll"#)
    let left = WindowsErrorReports.attachment(events: Data(odd.utf8))
    let reduced = String(decoding: left.contents, as: UTF8.self)
    #expect(reduced.contains("ModuleName: <left out>"))
    #expect(!reduced.contains("alice"))
  }

  @Test("No crash, and a log that could not be read, are said apart")
  func empty() {
    let none = WindowsErrorReports.attachment(events: Data())
    let unread = WindowsErrorReports.attachment(events: nil)
    #expect(String(decoding: none.contents, as: UTF8.self).contains("no crash"))
    #expect(String(decoding: unread.contents, as: UTF8.self).contains("could not be read"))
  }
}
