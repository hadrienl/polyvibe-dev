// swift-tools-version: 6.0
// Essai de #512, jetable : iroh-ffi lié hors des plateformes Apple. `prepare.sh` pose d'abord la
// liaison Swift, l'en-tête C et la bibliothèque statique d'une version publiée d'iroh-ffi.
import Foundation
import PackageDescription

let lib = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .appendingPathComponent("lib").path

let package = Package(
  name: "iroh-512",
  platforms: [.macOS("14.5")],
  targets: [
    .target(name: "Iroh"),
    .target(
      name: "IrohLib", dependencies: ["Iroh"], swiftSettings: [.swiftLanguageMode(.v5)],
      linkerSettings: [
        .unsafeFlags(["-L\(lib)"]),
        .linkedLibrary("iroh"),
        .linkedLibrary("m", .when(platforms: [.linux])),
        .linkedFramework("SystemConfiguration", .when(platforms: [.macOS])),
        .linkedFramework("Network", .when(platforms: [.macOS])),
        .linkedFramework("CoreWLAN", .when(platforms: [.macOS])),
        .linkedFramework("Security", .when(platforms: [.macOS])),
      ]
        + [
          "ws2_32", "userenv", "ntdll", "bcrypt", "crypt32", "iphlpapi", "ole32", "oleaut32",
          "advapi32", "secur32", "ncrypt", "wbemuuid", "runtimeobject", "propsys", "shell32",
          "wlanapi",
        ].map { .linkedLibrary($0, .when(platforms: [.windows])) }),
    .executableTarget(
      name: "probe", dependencies: ["IrohLib"], swiftSettings: [.swiftLanguageMode(.v5)]),
  ]
)
