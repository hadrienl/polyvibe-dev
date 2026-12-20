import Foundation

#if os(Windows)
  import WinSDK

  func registerDesktopFont(_ file: URL) -> Bool {
    file.path.withCString(encodedAs: UTF16.self) {
      AddFontResourceExW($0, DWORD(FR_PRIVATE), nil) > 0
    }
  }
#elseif os(Linux)
  import CThemeImages

  func registerDesktopFont(_ file: URL) -> Bool {
    file.withUnsafeFileSystemRepresentation { polyvibe_register_font($0) != 0 }
  }
#endif
