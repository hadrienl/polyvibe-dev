// swift-tools-version: 6.0

import PackageDescription

// Polyvibe on Windows and Linux (#493), and the proof window of #491 it grew from: SwiftCrossUI on
// WinUI 3 (Windows) and on GTK 4 (Linux), one executable whose backend follows the system. The Mac
// neither builds nor resolves it: its interface is SwiftUI, in App/VibeManagerApp, and Xcode never
// sees this package.
let package = Package(
  name: "VibeManagerWindows",
  products: [],
  targets: []
)

#if !os(macOS)
  // A commit, not a version: SwiftCrossUI has no release that builds with Swift 6.4.2 on Windows.
  package.dependencies = [
    .package(
      url: "https://github.com/moreSwift/swift-cross-ui.git",
      revision: "d624dcce32f7d9670d59cf87eb821fdc60c63a42"),
    // The application itself, and the terminal of the Terminal panel (#503).
    .package(path: "../../Packages/VibeManagerKit"),
    // The terminal's cells are SwiftTerm's positions (#503), at the version VibeManagerKit pins.
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0"),
  ]
  package.products = [.executable(name: "Polyvibe", targets: ["Polyvibe"])]
  package.targets = [
    .executableTarget(
      name: "Polyvibe",
      dependencies: [
        .product(name: "SwiftCrossUI", package: "swift-cross-ui"),
        .product(
          name: "WinUIBackend", package: "swift-cross-ui", condition: .when(platforms: [.windows])),
        .product(
          name: "GtkBackend", package: "swift-cross-ui", condition: .when(platforms: [.linux])),
        // The Terminal panel's shell and its view (#503).
        .product(name: "Gtk", package: "swift-cross-ui", condition: .when(platforms: [.linux])),
        .product(
          name: "VibeApplication", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
        .product(
          name: "VibeTerminal", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
        .product(
          name: "VibeTerminalScreen", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
        // The drawer's terminals, fed by their panes (#504).
        .product(
          name: "VibeTerminalReading", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
        .product(
          name: "SwiftTerm", package: "SwiftTerm", condition: .when(platforms: [.linux, .windows])),
        // The application itself (#493): its models, composed as the Mac composes them.
        .product(
          name: "VibeDesktopComposition", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
        .product(
          name: "VibePresentation", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
        .product(
          name: "VibePersistence", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
        .product(
          name: "VibeDomain", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
        // The web view's tabs, drawn by WebView2 and WebKitGTK (#506).
        .product(
          name: "VibeBrowser", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
        // The conversation written as text, for the native text views (#495).
        .product(
          name: "VibeConversationDocument", package: "VibeManagerKit",
          condition: .when(platforms: [.linux, .windows])),
      ],
      // swift-winui's generated bindings declare their events as mutable class properties, which
      // Swift 6's checks refuse to read; on Windows the target keeps Swift 5's, as WinUIBackend does.
      swiftSettings: [.swiftLanguageMode(.v5, .when(platforms: [.windows]))],
      // A window application on Windows, which opens no console of its own; WinUIBackend attaches
      // to the console it was started from, if any, for its output.
      linkerSettings: [
        .unsafeFlags(
          [
            "-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup",
            // As much stack as on Linux, and not Windows' megabyte: SwiftCrossUI lays a window out
            // by calls in one another, as deep as its views (#881).
            "-Xlinker", "/STACK:8388608",
          ],
          .when(platforms: [.windows])),
        // Polyvibe.pdb, kept apart from the package (#905): the names a crash file is read with. The
        // program itself only holds that file's name, and stays as small as without it.
        .unsafeFlags(
          [
            "-Xlinker", "/DEBUG", "-Xlinker", "/OPT:REF", "-Xlinker", "/OPT:ICF",
            "-Xlinker", "/PDBALTPATH:%_PDB%",
          ],
          .when(platforms: [.windows], configuration: .release)),
      ]
    )
  ]
  package.targets.append(
    .testTarget(
      name: "DesktopThemeTests",
      dependencies: [
        "Polyvibe", .product(name: "VibeApplication", package: "VibeManagerKit"),
        .product(name: "SwiftCrossUI", package: "swift-cross-ui"),
        .product(name: "VibePersistence", package: "VibeManagerKit"),
      ]))
  #if os(Linux)
    // The terminal's text for screen readers (#744): GTK's `GtkAccessibleText` is an interface a
    // GObject class implements in C; GTK 4's flags come from pkg-config.
    package.targets += [
      .systemLibrary(
        name: "CPolyvibeGtk", pkgConfig: "gtk4", providers: [.apt(["libgtk-4-dev"])]),
      .target(name: "CTerminalAccessible", dependencies: ["CPolyvibeGtk"]),
      // The conversation's text styles (#495): GTK sets a tag's properties through variadic
      // functions, which Swift cannot call.
      // The floating panel (#497) speaks to X11's window manager.
      .target(
        name: "CConversationText", dependencies: ["CPolyvibeGtk"],
        linkerSettings: [.linkedLibrary("X11")]),
      // The sidebar's list (#494): a `GtkListView` and its factory of rows, in C.
      .target(name: "CSidebarGtk", dependencies: ["CPolyvibeGtk"]),
      // The web view (#506): WebKitGTK, opened when it is wanted rather than linked.
      .target(name: "CWebKitGtk", dependencies: ["CPolyvibeGtk"]),
      // The notifications (#508): GVariant's functions are variadic.
      .target(name: "CNotificationsGtk", dependencies: ["CPolyvibeGtk"]),
      .target(
        name: "CThemeImages", dependencies: ["CPolyvibeGtk"],
        linkerSettings: [.linkedLibrary("fontconfig"), .linkedLibrary("pangoft2-1.0")]),
    ]
    for target in package.targets where target.name == "Polyvibe" {
      target.dependencies.append("CTerminalAccessible")
      target.dependencies.append("CConversationText")
      target.dependencies.append("CSidebarGtk")
      target.dependencies.append("CWebKitGtk")
      target.dependencies.append("CNotificationsGtk")
      target.dependencies.append("CThemeImages")
    }
  #endif
  #if os(Windows)
    // The terminal's text for UI Automation (#744): WinUI's text pattern, which swift-winui does
    // not project to Swift, written in C on the Windows SDK's COM headers.
    package.targets.append(
      .target(
        name: "CThemeWIC",
        linkerSettings: [
          .linkedLibrary("gdi32"), .linkedLibrary("windowscodecs"), .linkedLibrary("ole32"),
          .linkedLibrary("uuid"),
        ]))
    package.targets.append(.target(name: "CTerminalUIA"))
    // The single-threaded apartment WinUI expects, which swift-winui does not start in (#756).
    package.targets.append(
      .target(name: "CWinUIApartment", linkerSettings: [.linkedLibrary("ole32")]))
    // The file kept of a crash while the detailed log is on (#905): the application's side of it.
    package.targets.append(
      .target(name: "CCrashFiles", linkerSettings: [.linkedLibrary("advapi32")]))
    // Swift's main actor served at once by WinUI's message loop (#497).
    package.targets.append(
      .target(name: "CMainQueue", linkerSettings: [.linkedLibrary("user32")]))
    // The system's own panel to choose a folder (#497), which SwiftCrossUI does not open there.
    package.targets.append(
      .target(
        name: "CFolderPicker",
        linkerSettings: [.linkedLibrary("ole32"), .linkedLibrary("shell32")]))
    // WinSparkle (#515), opened from the package when it is there, and the installer it brings.
    package.targets.append(
      .target(name: "CWinSparkle", linkerSettings: [.linkedLibrary("version")]))
    package.targets.append(
      .target(
        name: "CComposerClipboard",
        linkerSettings: [.linkedLibrary("gdi32"), .linkedLibrary("user32")]))
    // The toasts and the taskbar's badge (#508), through COM interfaces swift-winui does not
    // project.
    package.targets.append(
      .target(
        name: "CSystemNotification",
        linkerSettings: [
          .linkedLibrary("advapi32"), .linkedLibrary("comctl32"), .linkedLibrary("gdi32"),
          .linkedLibrary("ole32"),
          .linkedLibrary("runtimeobject"), .linkedLibrary("shell32"), .linkedLibrary("user32"),
          .linkedLibrary("wtsapi32"),
        ]))
    for target in package.targets where target.name == "Polyvibe" {
      target.dependencies.append("CThemeWIC")
      target.dependencies.append("CTerminalUIA")
      target.dependencies.append("CWinUIApartment")
      target.dependencies.append("CCrashFiles")
      target.dependencies.append("CComposerClipboard")
      target.dependencies.append("CSystemNotification")
      target.dependencies.append("CFolderPicker")
      target.dependencies.append("CMainQueue")
      target.dependencies.append("CWinSparkle")
    }
  #endif
#endif
