import Foundation

#if os(Windows)
  import CThemeWIC
  import Synchronization
  import VibePersistence
  import WinSDK

  func desktopHasFont(_ family: String) -> Bool {
    family.withCString(encodedAs: UTF16.self) { polyvibe_has_font($0) != 0 }
  }

  /// The face WinUI is given for each family, by the name of its folder (`GoogleThemeFonts` keeps
  /// a family's faces in a folder of that very name): its Regular face, else the first registered.
  private let registeredFaces = Mutex<[String: (file: URL, isRegular: Bool)]>([:])

  /// Registers a face for this process only. GDI draws it; XAML's text, which DirectWrite draws
  /// from the system's collection, does not see a private GDI font: `desktopFontSource` hands
  /// WinUI the file itself.
  func registerDesktopFont(_ file: URL) -> Bool {
    let added = file.path.withCString(encodedAs: UTF16.self) {
      AddFontResourceExW($0, DWORD(FR_PRIVATE), nil) > 0
    }
    if added {
      let family = file.deletingLastPathComponent().lastPathComponent
      let isRegular = (try? Data(contentsOf: file)).map(GoogleThemeFonts.isRegularFace) ?? false
      registeredFaces.withLock { faces in
        if faces[family] == nil || (isRegular && faces[family]?.isRegular == false) {
          faces[family] = (file, isRegular)
        }
      }
    }
    return added
  }

  /// What WinUI's `FontFamily` is given for `family`: the file of the face this process registered,
  /// `file:///…/1.ttf#Family`, then the family's name for a font installed on the system.
  func desktopFontSource(_ family: String) -> String {
    guard let file = registeredFaces.withLock({ $0[family]?.file }) else { return family }
    return "\(file.absoluteString)#\(family), \(family)"
  }
#elseif os(Linux)
  import CThemeImages

  func desktopHasFont(_ family: String) -> Bool { polyvibe_has_font(family) != 0 }

  /// Adds a face to fontconfig's configuration for this process, then tells Pango, whose font map
  /// keeps the families it listed, on GTK's main loop.
  func registerDesktopFont(_ file: URL) -> Bool {
    file.withUnsafeFileSystemRepresentation { polyvibe_register_font($0) != 0 }
  }
#endif
