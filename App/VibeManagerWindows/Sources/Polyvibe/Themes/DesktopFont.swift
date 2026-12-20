import Foundation

#if os(Windows)
  import CThemeWIC
  import WinSDK

  func desktopHasFont(_ family: String) -> Bool {
    family.withCString(encodedAs: UTF16.self) { polyvibe_has_font($0) != 0 }
  }

  func registerDesktopFont(_ file: URL) -> Bool {
    file.path.withCString(encodedAs: UTF16.self) {
      AddFontResourceExW($0, DWORD(FR_PRIVATE), nil) > 0
    }
  }
#elseif os(Linux)
  import CThemeImages

  func desktopHasFont(_ family: String) -> Bool { polyvibe_has_font(family) != 0 }

  func registerDesktopFont(_ file: URL) -> Bool {
    file.withUnsafeFileSystemRepresentation { polyvibe_register_font($0) != 0 }
  }
#endif
