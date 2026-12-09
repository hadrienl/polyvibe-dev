// swift-tools-version: 6.0

import PackageDescription

// The proof window of #491: SwiftCrossUI on WinUI 3 (Windows) and on GTK 4 (Linux), one executable
// whose backend follows the system. The Mac neither builds nor resolves it: its interface is
// SwiftUI, in App/VibeManagerApp, and Xcode never sees this package.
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
    // The application's launcher for every child, for the Windows App Runtime's installer.
    .package(path: "../../Packages/VibeManagerKit"),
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
        .product(
          name: "VibeProcess", package: "VibeManagerKit", condition: .when(platforms: [.windows])),
      ],
      // swift-winui's generated bindings declare their events as mutable class properties, which
      // Swift 6's checks refuse to read; on Windows the target keeps Swift 5's, as WinUIBackend does.
      swiftSettings: [.swiftLanguageMode(.v5, .when(platforms: [.windows]))],
      // A window application on Windows, which opens no console of its own; WinUIBackend attaches
      // to the console it was started from, if any, for its output.
      linkerSettings: [
        .unsafeFlags(
          ["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"],
          .when(platforms: [.windows]))
      ]
    )
  ]
#endif
