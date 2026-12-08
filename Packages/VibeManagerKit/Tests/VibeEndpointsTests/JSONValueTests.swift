import Foundation
import Testing

@testable import VibeEndpoints

@Suite("JSON values")
struct JSONValueTests {
  @Test("Booleans read as booleans and small integers as numbers, on every platform (#489)")
  func booleansAndNumbers() throws {
    let value = try JSONValue(parsing: #"[true, false, 0, 1, 127, -1, 1.5]"#)
    #expect(
      value == .array([.bool(true), .bool(false), .number(0), .number(1), .number(127), .number(-1), .number(1.5)]))
    // `max_tokens: 1` stays a number.
    #expect(try JSONValue(parsing: #"{"max_tokens":1}"#) == .object(["max_tokens": .number(1)]))
  }
}
