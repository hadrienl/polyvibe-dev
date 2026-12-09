/// What a session's reader hands over: a pseudo terminal's on the Mac and Linux, a pseudo
/// console's on Windows (#501).
enum TerminalReadEvent: Sendable {
  case bytes([UInt8])
  case endOfFile
}
