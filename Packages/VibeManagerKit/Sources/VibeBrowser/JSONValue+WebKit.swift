import Foundation
import VibeAgentTools

// Read from the Objective-C objects WebKit gives back (#492): CoreFoundation, the Mac's alone, so
// it stays with the web view, out of VibeAgentTools.
extension JSONValue {
  /// What WebKit hands back from a script, or `JSONSerialization` from a document.
  public init(any value: Any?) {
    switch value {
    case nil, is NSNull: self = .null
    case let value as NSNumber:
      // A boolean crosses Objective-C as an NSNumber of its own class. Asked first: a number that
      // is 0 or 1 also casts to `Bool`.
      if CFGetTypeID(value) == CFBooleanGetTypeID() {
        self = .bool(value.boolValue)
      } else {
        self = .number(value.doubleValue)
      }
    case let value as String: self = .string(value)
    case let value as [Any]: self = .array(value.map { JSONValue(any: $0) })
    case let value as [String: Any]: self = .object(value.mapValues { JSONValue(any: $0) })
    case let value as Date: self = .string(ISO8601DateFormatter().string(from: value))
    default: self = .string(String(describing: value!))
    }
  }
}
