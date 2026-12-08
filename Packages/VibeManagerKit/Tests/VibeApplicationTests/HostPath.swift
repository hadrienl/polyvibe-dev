/// A path written as on the Mac, `/Users/test/app`, as the platform running the tests writes it:
/// itself on the Mac and Linux, `C:\Users\test\app` on Windows, where `/Users/…` is no absolute
/// path (#490). For tests whose paths are data, not files they touch.
func hostPath(_ posix: String) -> String {
  #if os(Windows)
    "C:" + posix.replacingOccurrences(of: "/", with: "\\")
  #else
    posix
  #endif
}
