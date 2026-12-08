import Foundation
import Testing

@testable import VibeApplication

/// A JSON boolean is told from a number alike on the Mac, through CoreFoundation, and on Windows
/// and Linux, which have none to ask (#484).
@Suite("A JSON boolean is not a number")
struct JSONBooleanTests {
  @Test("true and false are booleans; 0, 1 and 1.5 are numbers")
  func booleans() throws {
    let data = Data(#"{"yes": true, "no": false, "zero": 0, "one": 1, "half": 1.5}"#.utf8)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let flags = try ["yes", "no", "zero", "one", "half"].map { key in
      try #require(object[key] as? NSNumber).isJSONBoolean
    }
    #expect(flags == [true, true, false, false, false])
  }
}
