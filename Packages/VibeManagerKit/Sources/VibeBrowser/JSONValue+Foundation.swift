import Foundation
import VibeAgentTools

// What a page's script gives, outside the Mac (#507): the JSON the engine answers with, read by
// `JSONSerialization`. The Mac's, which reads WebKit's own objects, is in JSONValue+WebKit.swift.
#if !canImport(Darwin)
  extension JSONValue {
    public init(any value: Any?) {
      switch value {
      case nil, is NSNull: self = .null
      // Asked by its very type: a number that is 0 or 1 also casts to `Bool`.
      case let value? where type(of: value) == Bool.self: self = .bool(value as? Bool ?? false)
      case let value as NSNumber:
        // A boolean is the only one JSON gives as a character.
        self =
          String(cString: value.objCType) == "c"
          ? .bool(value.boolValue) : .number(value.doubleValue)
      case let value as String: self = .string(value)
      case let value as [Any]: self = .array(value.map { JSONValue(any: $0) })
      case let value as [String: Any]: self = .object(value.mapValues { JSONValue(any: $0) })
      case let value?: self = .string(String(describing: value))
      }
    }
  }
#endif
