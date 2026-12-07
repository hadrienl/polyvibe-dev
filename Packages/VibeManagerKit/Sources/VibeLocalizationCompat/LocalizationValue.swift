#if !canImport(Darwin)
  import Foundation

  extension String {
    /// Foundation's `String.LocalizationValue`, which only Apple's platforms have (#483): a text
    /// to translate, with its interpolated arguments kept apart.
    ///
    /// The key is built as Foundation builds it on the Mac, so that it is the one of the catalogs:
    /// each argument becomes its placeholder — `%@` for a text, `%lld` for an `Int`, `%llu`,
    /// `%d`, `%u`, `%lf`, `%f` for the other numbers — and a `%` written in a text with arguments
    /// is doubled. A text without any argument is its own key, `%` included.
    public struct LocalizationValue: Sendable, Hashable, ExpressibleByStringInterpolation {
      /// An interpolated argument, formatted in the user's locale once the text is translated.
      public enum Argument: Sendable, Hashable {
        case string(String)
        case signedInteger(Int64)
        case unsignedInteger(UInt64)
        case double(Double)
        /// Translated in the same language as the text it is part of.
        indirect case resource(LocalizedStringResource)
      }

      /// The key of the catalogs, with a placeholder where each argument goes.
      public let key: String
      public let arguments: [Argument]

      public init(_ value: String) {
        key = value
        arguments = []
      }

      public init(stringLiteral value: String) {
        self.init(value)
      }

      public init(stringInterpolation: StringInterpolation) {
        key = stringInterpolation.key
        arguments = stringInterpolation.arguments
      }

      public struct StringInterpolation: StringInterpolationProtocol, Sendable {
        var key = ""
        var arguments: [Argument] = []

        public init(literalCapacity: Int, interpolationCount: Int) {
          key.reserveCapacity(literalCapacity + 4 * interpolationCount)
        }

        public mutating func appendLiteral(_ literal: String) {
          key += literal.replacingOccurrences(of: "%", with: "%%")
        }

        public mutating func appendInterpolation(_ string: String) {
          append("%@", .string(string))
        }

        public mutating func appendInterpolation(_ string: some StringProtocol) {
          append("%@", .string(String(string)))
        }

        public mutating func appendInterpolation(_ resource: LocalizedStringResource) {
          append("%@", .resource(resource))
        }

        public mutating func appendInterpolation(_ value: Int) {
          append("%lld", .signedInteger(Int64(value)))
        }

        public mutating func appendInterpolation(_ value: Int64) {
          append("%lld", .signedInteger(value))
        }

        public mutating func appendInterpolation(_ value: Int32) {
          append("%d", .signedInteger(Int64(value)))
        }

        public mutating func appendInterpolation(_ value: Int16) {
          append("%d", .signedInteger(Int64(value)))
        }

        public mutating func appendInterpolation(_ value: Int8) {
          append("%d", .signedInteger(Int64(value)))
        }

        public mutating func appendInterpolation(_ value: UInt) {
          append("%llu", .unsignedInteger(UInt64(value)))
        }

        public mutating func appendInterpolation(_ value: UInt64) {
          append("%llu", .unsignedInteger(value))
        }

        public mutating func appendInterpolation(_ value: UInt32) {
          append("%u", .unsignedInteger(UInt64(value)))
        }

        public mutating func appendInterpolation(_ value: UInt16) {
          append("%u", .unsignedInteger(UInt64(value)))
        }

        public mutating func appendInterpolation(_ value: UInt8) {
          append("%u", .unsignedInteger(UInt64(value)))
        }

        public mutating func appendInterpolation(_ value: Double) {
          append("%lf", .double(value))
        }

        public mutating func appendInterpolation(_ value: Float) {
          append("%f", .double(Double(value)))
        }

        public mutating func appendInterpolation(_ value: CGFloat) {
          append("%lf", .double(Double(value)))
        }

        /// Any other value — a `Bool`, a `URL`, a `Date` — as its description, as on the Mac.
        @_disfavoredOverload
        public mutating func appendInterpolation(_ value: some CustomStringConvertible) {
          append("%@", .string(value.description))
        }

        private mutating func append(_ placeholder: String, _ argument: Argument) {
          key += placeholder
          arguments.append(argument)
        }
      }
    }
  }
#endif
