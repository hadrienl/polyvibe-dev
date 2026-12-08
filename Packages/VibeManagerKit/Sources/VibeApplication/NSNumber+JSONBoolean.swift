import Foundation

#if canImport(Darwin)
  import CoreFoundation
#endif

extension NSNumber {
  /// Whether JSONSerialization read this number from `true` or `false` rather than from a number.
  public var isJSONBoolean: Bool {
    #if canImport(Darwin)
      CFGetTypeID(self) == CFBooleanGetTypeID()
    #else
      // Windows has no CoreFoundation to ask (#484). swift-corelibs-foundation makes a JSON boolean
      // a `char`, and a number in JSON never one.
      String(cString: objCType) == "c"
    #endif
  }
}
