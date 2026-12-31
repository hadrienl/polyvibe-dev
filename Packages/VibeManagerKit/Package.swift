// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "VibeManagerKit",
  // English is the development language, and the one a string falls back to when the catalog has
  // no translation for the user's language (docs/localization.md).
  defaultLocalization: "en",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "VibeDomain", targets: ["VibeDomain"]),
    .library(name: "VibeApplication", targets: ["VibeApplication"]),
    .library(name: "VibePersistence", targets: ["VibePersistence"]),
    .library(name: "VibeProcess", targets: ["VibeProcess"]),
    .library(name: "VibeAgents", targets: ["VibeAgents"]),
    .library(name: "VibeTerminal", targets: ["VibeTerminal"]),
    .library(name: "VibeGit", targets: ["VibeGit"]),
    .library(name: "VibeTerminalScreen", targets: ["VibeTerminalScreen"]),
    .library(name: "VibeTerminalReading", targets: ["VibeTerminalReading"]),
    .library(name: "VibeTerminalUI", targets: ["VibeTerminalUI"]),
    .library(name: "VibeBrowser", targets: ["VibeBrowser"]),
    .library(name: "VibeDevices", targets: ["VibeDevices"]),
    .library(name: "VibeConversationUI", targets: ["VibeConversationUI"]),
    .library(name: "VibeMarkdown", targets: ["VibeMarkdown"]),
    .library(name: "VibeConversationDocument", targets: ["VibeConversationDocument"]),
    .library(name: "VibeAvatar", targets: ["VibeAvatar"]),
    .library(name: "VibePresentation", targets: ["VibePresentation"]),
    .library(name: "VibeUI", targets: ["VibeUI"]),
    .library(name: "VibeComposition", targets: ["VibeComposition"]),
    .library(name: "VibeUpdates", targets: ["VibeUpdates"]),
    .library(name: "VibeEndpoints", targets: ["VibeEndpoints"]),
    .library(name: "VibeDictation", targets: ["VibeDictation"]),
    .library(name: "VibeCompanionLink", targets: ["VibeCompanionLink"]),
    .executable(name: "vibe-gateway", targets: ["vibe-gateway"]),
  ],
  dependencies: [
    // Pinned exactly: the emulator parses untrusted output, so its version is a deliberate
    // choice rather than whatever a range resolves to.
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0"),
    // Pinned exactly for the same reason: it parses what an agent wrote. 0.6.0 is the last release
    // whose manifest the Swift 6.1 of CI's Xcode 16.4 can read; later ones ask for tools 6.2.
    .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.6.0"),
    // Pinned exactly: it replaces the application on disk, and `Scripts/release.sh` signs the
    // archives with the `sign_update` of this very version (#92).
    .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.10.0"),
    // Pinned exactly: Whisper on this Mac for the composer's dictation (#340). The package is
    // named after Argmax's whole kit; only its WhisperKit library is linked.
    .package(url: "https://github.com/argmaxinc/WhisperKit.git", exact: "1.1.1"),
    // The mobile companion of #347: what the Mac and the iPhone share. Only its wire is linked
    // here, never its CloudKit side, which lives in the companion agent (ADR 0021).
    .package(path: "../CompanionKit"),
  ],
  targets: [
    // Every target whose text reaches the user carries its own string catalog.
    .target(name: "VibeDomain", resources: [.process("Localizable.xcstrings")]),
    .target(
      name: "VibeApplication",
      dependencies: ["VibeDomain"],
      resources: [.process("Localizable.xcstrings")]
    ),
    .target(
      name: "VibePersistence",
      dependencies: ["VibeApplication", "VibeDomain"],
      // The model prices for a first launch offline (#574), from Scripts/update-model-prices.sh.
      resources: [
        .process("Localizable.xcstrings"), .copy("Resources/model-prices.json"),
        .copy("Resources/exchange-rates.json"),
      ]
    ),
    // The one way to run a child that is not a terminal, and the guard that stops every child
    // group the application started when it exits. Depends on nothing: it is infrastructure.
    .target(name: "VibeProcess"),
    .target(
      name: "VibeAgents",
      dependencies: ["VibeApplication", "VibeDomain", "VibeProcess"],
      // The mock agent, in PowerShell for Windows (#487).
      resources: [
        .copy("Resources/mock-agent.sh"), .copy("Resources/mock-agent.ps1"),
        .process("Localizable.xcstrings"),
      ]
    ),
    .target(
      name: "VibeTerminal",
      dependencies: ["VibeApplication", "VibeDomain", "VibeProcess"],
      resources: [.process("Localizable.xcstrings")]
    ),
    .target(
      name: "VibeGit",
      dependencies: ["VibeApplication", "VibeDomain", "VibeProcess"],
      resources: [.process("Localizable.xcstrings")]
    ),
    // What a terminal shows and what it is sent, without drawing it (#503): SwiftTerm's emulator,
    // the grid read out with its colours, the keys and the mouse told the program, the selection,
    // the links, the text a screen reader reads. Shared by the Mac's view and those of Windows and
    // Linux; it imports no interface framework (AppKit only for the Mac's double-click interval).
    .target(
      name: "VibeTerminalScreen",
      dependencies: ["VibeApplication", .product(name: "SwiftTerm", package: "SwiftTerm")]
    ),
    // The text of a terminal read back by SwiftTerm without a view (#493): what the launcher reads
    // of an agent's screen, on the three platforms. VibeTerminalUI re-exports it. And what feeds
    // the views of Windows and Linux a pane's output (#504).
    .target(
      name: "VibeTerminalReading",
      dependencies: [
        "VibeApplication", "VibePresentation", "VibeTerminalScreen",
        .product(name: "SwiftTerm", package: "SwiftTerm"),
      ]
    ),
    .target(
      name: "VibeTerminalUI",
      dependencies: [
        // VibeConversationUI for its instant tooltip, on the status bar's icons (#575).
        "VibeApplication", "VibeConversationUI", "VibeDomain", "VibePresentation",
        "VibeTerminalReading", "VibeTerminalScreen",
        .product(name: "SwiftTerm", package: "SwiftTerm"),
      ],
      resources: [.process("Localizable.xcstrings")]
    ),
    // The session's web view (#69): its tabs and their pages, and the channel through which an
    // agent drives them. WebKit and sockets; no view: the panel is drawn by VibeUI. It names no
    // user-facing sentence either — what it says is said to the agent, in English.
    .target(
      name: "VibeBrowser",
      dependencies: [
        "VibeAgentTools", "VibeApplication", "VibeDevices", "VibeDomain", "VibeProcess",
        "VibeTerminal",
      ]
    ),
    // The servers of tools an agent is given — the web view's, the coordinator's — and what their
    // tools give back (#352, #492): no web view, for the models that run the coordinator's tools.
    .target(name: "VibeAgentTools", dependencies: ["VibeDomain"]),
    // The simulators and emulators running on the Mac, and the bridges that show them (#480):
    // shared by the web view's tabs and the companion agent's mirror.
    .target(name: "VibeDevices", dependencies: ["VibeProcess"]),
    // The conversation view of #38: Markdown, code and diffs drawn from a transcript. Its own
    // module, so that the Markdown parser stays out of everything else, as SwiftTerm does.
    // CompanionCore for the rule of following the end, which the companion's conversation shares
    // (#699).
    .target(
      name: "VibeConversationUI",
      dependencies: [
        // VibePresentation for the wording of permissions, shared with the palette (#492).
        "VibeApplication", "VibeDomain", "VibePresentation", "VibeMarkdown",
        .product(name: "CompanionCore", package: "CompanionKit"),
      ],
      resources: [.process("Localizable.xcstrings")]
    ),
    // A message's Markdown parsed, cut into prose and blocks, its code coloured (#495): what the
    // Mac's conversation and those of Windows and Linux share, without SwiftUI. VibeConversationUI
    // re-exports it.
    .target(
      name: "VibeMarkdown",
      dependencies: ["VibeApplication", .product(name: "Markdown", package: "swift-markdown")]
    ),
    // The conversation of Windows and Linux as text (#495): its blocks written as paragraphs and
    // runs of text for one native text view — a selection crosses messages there —, the page of
    // blocks shown, and what changed since the last one. No view: each platform draws it.
    .target(
      name: "VibeConversationDocument",
      dependencies: ["VibeApplication", "VibeDomain", "VibeMarkdown", "VibePresentation"],
      resources: [.process("Localizable.xcstrings")]
    ),
    // The avatar of the floating panel (#41): images decoded with bounds, backgrounds removed,
    // sheets cut, archives read and written, the avatar kept on disk. ImageIO, Core Graphics and
    // Vision on the Mac, the system's codecs elsewhere (#510); no view, and no sentence of its own: its problems are said by VibeUI.
    .target(
      name: "VibeAvatar",
      dependencies: ["VibeApplication", "VibePersistence"],
      resources: [.copy("Resources/DefaultAvatar.zip")]
    ),
    // What the windows show and do, without the windows (#492): the models of the interface, shared
    // by the Mac's views and those of Windows and Linux. Neither SwiftUI nor AppKit: what they did
    // for a model goes through a port of its own (`Ports/`), answered by each platform's views.
    .target(
      name: "VibePresentation",
      dependencies: ["VibeAgentTools", "VibeApplication", "VibeDomain"],
      resources: [.process("Localizable.xcstrings")]
    ),
    .target(
      name: "VibeUI",
      dependencies: [
        "VibeAgentTools", "VibeApplication", "VibeBrowser", "VibeDevices", "VibeDomain",
        "VibePresentation", "VibeTerminalReading", "VibeTerminalUI", "VibeConversationUI",
        .product(name: "CompanionCore", package: "CompanionKit"),
      ],
      resources: [.process("Localizable.xcstrings")]
    ),
    // The composer's dictation (#340): the microphone through an audio engine, and Whisper on
    // this Mac through WhisperKit; the answers read aloud with Qwen3-TTS through TTSKit (#357).
    // Behind the ports of VibeApplication. No view, no sentence.
    .target(
      name: "VibeDictation",
      dependencies: [
        "VibeApplication", .product(name: "WhisperKit", package: "WhisperKit"),
        .product(name: "TTSKit", package: "WhisperKit"),
      ]
    ),
    // The mobile companion (#347): the link to the companion agent embedded in the bundle, which
    // alone holds the iCloud entitlement, and the alert of a test received. No CloudKit here.
    .target(
      name: "VibeCompanionLink",
      dependencies: [
        "VibeApplication", "VibeTerminal",
        .product(name: "CompanionCore", package: "CompanionKit"),
        .product(name: "CompanionWire", package: "CompanionKit"),
      ],
      resources: [.process("Localizable.xcstrings")]
    ),
    // The application, composed. Out of the application target so that a test can compose it.
    .target(
      name: "VibeComposition",
      dependencies: [
        "VibeAgents", "VibeApplication", "VibeAvatar", "VibeBrowser", "VibeCompanionLink",
        "VibeDictation", "VibeDomain",
        "VibeEndpoints", "VibeGit", "VibePersistence", "VibeProcess", "VibeTerminal",
        "VibeTerminalUI",
        "VibeConversationUI", "VibePresentation", "VibeUI",
        .product(name: "CompanionCore", package: "CompanionKit"),
      ]
    ),
    // The application's updater (#92): Sparkle, behind the `SoftwareUpdating` port. Linked by the
    // application alone, which has the bundle an updater replaces; the composition never sees it.
    .target(
      name: "VibeUpdates",
      dependencies: ["VibeApplication", .product(name: "Sparkle", package: "Sparkle")]
    ),
    // The gateway of #107: Claude Code or Codex on one side, any model endpoint on the other, and
    // the translation between their protocols. Foundation and Network only: it runs in a process
    // of its own, and depends on nothing that could bring a window or a terminal with it: the
    // domain alone, for the endpoints it reads from their file.
    .target(name: "VibeEndpoints", dependencies: ["VibeDomain", "VibeApplication"]),
    // The gateway on the command line, for the benchmark of `Benchmarks/agent-tasks` and for
    // trying an endpoint by hand. The application runs the same code from its own binary.
    .executableTarget(
      name: "vibe-gateway", dependencies: ["VibeEndpoints"], path: "Tools/vibe-gateway"),
    // The terminal host in a process of its own, for the tests that need one to outlive their
    // client or to be killed. The application runs the same code from its own binary.
    .executableTarget(
      name: "VibeTerminalHostFixture",
      dependencies: ["VibeTerminal", "VibeApplication", "VibePersistence"],
      path: "Tests/VibeTerminalHostFixture"
    ),
    // The web view's bridge in a process of its own (#69): the channel accepts a process by where
    // it descends from, which only a real child process can show.
    .executableTarget(
      name: "VibeBrowserBridgeFixture",
      dependencies: ["VibeBrowser", "VibeTerminal"],
      path: "Tests/VibeBrowserBridgeFixture"
    ),
    // Resolves a string in a given language, from the catalog of the module it belongs to.
    .target(name: "VibeLocalizationTesting", path: "Tests/VibeLocalizationTesting"),
    // What every library of avatars does, run against the one in memory and the one on disk (#154).
    .target(
      name: "VibeAvatarLibraryTesting", dependencies: ["VibeApplication"],
      path: "Tests/VibeAvatarLibraryTesting"),
    .testTarget(
      name: "VibeDomainTests", dependencies: ["VibeDomain", "VibeLocalizationTesting"]),
    .testTarget(name: "VibeProcessTests", dependencies: ["VibeProcess"]),
    .testTarget(name: "VibeDevicesTests", dependencies: ["VibeDevices"]),
    .testTarget(
      name: "VibeApplicationTests",
      dependencies: [
        "VibeApplication", "VibeDomain", "VibeLocalizationTesting", "VibeAvatarLibraryTesting",
      ]
    ),
    // What VibeApplication must answer alike on the Mac, Windows and Linux (#484): its hashes, and
    // the file types the other two read from a table, against UTType's answers on the Mac.
    .testTarget(
      name: "VibeApplicationPortableTests", dependencies: ["VibeApplication", "VibeDomain"]),
    .testTarget(
      name: "VibePersistenceTests",
      // VibeProcess reads the diagnostics archive back with the system's `unzip`.
      dependencies: [
        "VibePersistence", "VibeApplication", "VibeDomain", "VibeProcess",
        "VibeLocalizationTesting",
      ],
      // A session store written on a Mac, read from its source path on every platform (#488).
      exclude: ["Fixtures"]
    ),
    .testTarget(
      name: "VibeAgentsTests",
      // VibeTerminal is a test only dependency: the Codex integration test runs the launch
      // plan through the real supervisor, which is the only way to prove that no escaping
      // happens between a provider and a process.
      dependencies: ["VibeAgents", "VibeApplication", "VibeDomain", "VibeTerminal"],
      // Transcripts recorded on Windows and Linux (#487), read from the source tree.
      exclude: ["Fixtures"]
    ),
    .testTarget(
      name: "VibeEndpointsTests", dependencies: ["VibeEndpoints", "VibeApplication", "VibeDomain"]),
    .testTarget(name: "VibeUpdatesTests", dependencies: ["VibeUpdates", "VibeApplication"]),
    .testTarget(
      name: "VibeGitTests",
      dependencies: ["VibeGit", "VibeApplication", "VibeDomain"]
    ),
    .testTarget(
      name: "VibeTerminalTests",
      // The fixture is listed so that it is built before the tests that spawn it. VibeProcess
      // measures the memory a terminal costs (#501).
      dependencies: [
        "VibeTerminal", "VibeApplication", "VibeDomain", "VibeProcess", "VibeTerminalHostFixture",
      ]
    ),
    .testTarget(
      name: "VibeTerminalScreenTests",
      dependencies: ["VibeTerminalScreen", .product(name: "SwiftTerm", package: "SwiftTerm")]
    ),
    .testTarget(
      name: "VibeTerminalReadingTests",
      dependencies: [
        "VibeTerminalReading", "VibeTerminalScreen", "VibeApplication", "VibeDomain",
        "VibePresentation",
      ]
    ),
    .testTarget(
      name: "VibeTerminalUITests",
      dependencies: [
        "VibeTerminalUI", "VibeApplication", "VibeDomain", "VibeLocalizationTesting",
        .product(name: "SwiftTerm", package: "SwiftTerm"),
      ]
    ),
    // The application composed for real — file store, runtime document, terminal host in a process
    // of its own, real Git repositories — driven the way the interface drives it (#19).
    .testTarget(
      name: "VibeScenarioTests",
      dependencies: [
        "VibeComposition", "VibeUI", "VibeApplication", "VibeDomain", "VibeAgents",
        "VibeTerminal", "VibeTerminalUI", "VibePersistence", "VibeGit", "VibeProcess",
        "VibeTerminalHostFixture", "VibeBrowser", "VibeBrowserBridgeFixture",
      ]
    ),
    // The web view's tabs over an engine that draws nothing (#506): what the three platforms share.
    .testTarget(
      name: "VibeBrowserEngineTests",
      dependencies: ["VibeBrowser", "VibeApplication", "VibeDomain"]),
    .testTarget(
      name: "VibeBrowserTests",
      dependencies: [
        "VibeBrowser", "VibeApplication", "VibeDomain", "VibeProcess", "VibeTerminal",
        "VibeBrowserBridgeFixture",
      ]
    ),
    .testTarget(name: "VibeMarkdownTests", dependencies: ["VibeMarkdown"]),
    .testTarget(
      name: "VibeConversationDocumentTests",
      dependencies: [
        "VibeConversationDocument", "VibeApplication", "VibeDomain", "VibeMarkdown",
        "VibePresentation",
      ]
    ),
    .testTarget(
      name: "VibeConversationUITests",
      dependencies: [
        "VibeConversationUI", "VibeApplication", "VibeDomain", "VibeLocalizationTesting",
        "VibePresentation",
      ]
    ),
    .testTarget(
      name: "VibeAvatarTests",
      dependencies: [
        "VibeAvatar", "VibeApplication", "VibePersistence", "VibeAvatarLibraryTesting",
      ],
      // One by one: on Linux, copying the folder whole fails now and then ("encountered an I/O
      // error").
      resources: [
        .copy("Fixtures/avatar-linux.zip"), .copy("Fixtures/avatar-windows.zip"),
        .copy("Fixtures/codex-expression.png"), .copy("Fixtures/codex-sheet.jpg"),
      ]
    ),
    .testTarget(
      name: "VibeUITests",
      dependencies: [
        "VibeUI", "VibeApplication", "VibeDomain", "VibePresentation", "VibeTerminalUI",
        "VibeLocalizationTesting", "VibePersistence",
      ]
    ),
    .testTarget(
      name: "VibePresentationTests",
      dependencies: [
        "VibePresentation", "VibeApplication", "VibeDomain", "VibeLocalizationTesting",
      ]
    ),
  ]
)

// Windows and Linux (#481): only what has been ported is declared there, so that resolving the
// package never fetches a dependency that is Apple's alone. Everything above stays as it is for the
// Mac. A ticket that ports a module adds it to this list, and its tests once they build there:
// `swift test` builds every test target declared.
#if os(macOS)
  // The rule of following the end of a conversation (#699), which the companion shares. Windows and
  // Linux, which do not resolve CompanionKit, have a copy (ConversationScrollState.swift).
  for target in package.targets where target.name == "VibePresentation" {
    target.dependencies.append(.product(name: "CompanionCore", package: "CompanionKit"))
  }
#endif
#if !os(macOS)
  let portedOutsideMac: Set<String> = [
    "VibeDomain", "VibeApplication", "VibeProcess", "VibePersistence", "VibeGit", "VibeAgents",
    "VibeEndpoints", "vibe-gateway", "VibeLocalizationTesting", "VibeAvatarLibraryTesting",
    "VibeProcessTests", "VibeApplicationPortableTests", "VibeGitTests", "VibeAgentsTests",
    "VibeEndpointsTests", "VibePersistenceTests", "VibeDomainTests", "VibeApplicationTests",
    "VibePresentation", "VibePresentationTests", "VibeAgentTools",
    "VibeTerminal", "VibeTerminalTests", "VibeTerminalHostFixture",
    "VibeTerminalScreen", "VibeTerminalScreenTests",
    "VibeTerminalReading", "VibeTerminalReadingTests",
    "VibeMarkdown", "VibeMarkdownTests", "VibeConversationDocument",
    "VibeConversationDocumentTests",
    "VibeBrowser", "VibeBrowserEngineTests", "VibeBrowserTests", "VibeBrowserBridgeFixture",
    "VibeAvatar", "VibeAvatarTests",
  ]
  package.targets.removeAll { !portedOutsideMac.contains($0.name) }
  package.products.removeAll { !portedOutsideMac.contains($0.name) }
  package.dependencies.removeAll()
  // Hashes outside Apple's platforms, where CryptoKit does not exist (#484). Pinned exactly, as
  // every dependency of this package; the Mac keeps CryptoKit and never resolves it.
  package.dependencies.append(
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.1.2"))
  // The terminal's emulator (#503), the Mac's own version: its views are each platform's.
  package.dependencies.append(
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0"))
  // The conversation's Markdown (#495), the Mac's own version.
  package.dependencies.append(
    .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.6.0"))
  for target in package.targets
  where ["VibeApplication", "VibeAgents", "VibeTerminal", "VibePersistence"].contains(target.name) {
    target.dependencies.append(.product(name: "Crypto", package: "swift-crypto"))
  }
  // The application of Windows and Linux, composed (#493), as VibeComposition composes the Mac's:
  // declared here alone, the Mac never builds it.
  package.targets += [
    .target(
      name: "VibeDesktopComposition",
      dependencies: [
        "VibeAgents", "VibeApplication", "VibeDomain", "VibeGit", "VibePersistence",
        "VibePresentation", "VibeTerminal", "VibeTerminalReading", "VibeMarkdown",
        "VibeConversationDocument", "VibeAvatar", "VibeBrowser", "VibeLocalizationCompat",
        "VibeDesktopSpeech", "VibeProcess",
        // The updates' signatures (#515).
        .product(name: "Crypto", package: "swift-crypto"),
      ],
      // Compiled next to the executable by Scripts/compile-xcstrings.py, not by SwiftPM (#483).
      exclude: ["Localizable.xcstrings"]),
    // The application's binary as an agent starts it, and a stand-in for the agents themselves
    // (#505). Listed by the tests so that it is built before them.
    .executableTarget(
      name: "VibeStandInAgentFixture",
      dependencies: ["VibeAgentTools", "VibeAgents", "VibeBrowser", "VibeProcess", "VibeTerminal"],
      path: "Tests/VibeStandInAgentFixture"),
    .testTarget(
      name: "VibeDesktopCompositionTests",
      dependencies: [
        "VibeDesktopComposition", "VibeAgents", "VibeApplication", "VibeAvatar", "VibeBrowser",
        "VibeConversationDocument", "VibeDomain", "VibePresentation", "VibeProcess",
        "VibeLocalizationTesting", "VibeTerminal", "VibeTerminalReading", "VibeStandInAgentFixture",
        .product(name: "Crypto", package: "swift-crypto"),
      ]),
  ]
  package.products.append(
    .library(name: "VibeDesktopComposition", targets: ["VibeDesktopComposition"]))
  // Dictation and reading aloud (#511): whisper.cpp, copied by Scripts/update-whisper.sh and run on
  // the processor; the microphone and the speakers of each system; the Mac's ports over them.
  package.cxxLanguageStandard = .cxx17
  let whisperHeaders = [
    "../CWhisper/vendor/include", "../CWhisper/vendor/src", "../CWhisper/vendor/ggml/include",
    "../CWhisper/vendor/ggml/src", "../CWhisperCPU/vendor", "../CWhisperCPU/vendor/ggml-cpu",
  ]
  // Optimised in a debug build as well, where a second of speech would take minutes. Its warnings
  // are its authors'.
  var whisperFlags = [
    "-O3", "-DNDEBUG", "-w", "-DGGML_USE_CPU", "-DGGML_USE_LLAMAFILE", "-DGGML_SCHED_MAX_COPIES=4",
  ]
  #if os(Windows)
    whisperFlags += ["-D_CRT_SECURE_NO_WARNINGS", "-DNOMINMAX"]
  #else
    whisperFlags.append("-D_GNU_SOURCE")
  #endif
  // Its processor code alone is compiled for AVX2: on a processor without it none of it runs, and
  // dictation is not offered (`polyvibe_whisper_is_supported`).
  #if arch(x86_64)
    let whisperProcessorFlags = whisperFlags + ["-mavx2", "-mfma", "-mf16c", "-mbmi2"]
  #else
    let whisperProcessorFlags = whisperFlags + ["-DGGML_CPU_GENERIC"]
  #endif
  package.targets += [
    .target(
      name: "CWhisperCPU", exclude: ["vendor/LICENSE"],
      cSettings: whisperHeaders.map { .headerSearchPath($0) }
        + [.unsafeFlags(whisperProcessorFlags)],
      cxxSettings: whisperHeaders.map { .headerSearchPath($0) }
        + [.unsafeFlags(whisperProcessorFlags)],
      // The processor's name, read from the registry.
      linkerSettings: [.linkedLibrary("advapi32", .when(platforms: [.windows]))]),
    .target(
      name: "CWhisper", dependencies: ["CWhisperCPU"],
      exclude: ["vendor/LICENSE", "vendor/COMMIT"],
      cSettings: whisperHeaders.map { .headerSearchPath($0) } + [.unsafeFlags(whisperFlags)],
      cxxSettings: whisperHeaders.map { .headerSearchPath($0) }
        + [.unsafeFlags(whisperFlags), .define("WHISPER_VERSION", to: "\"1.9.6\"")]),
    .target(
      name: "CDesktopAudio",
      linkerSettings: [
        .linkedLibrary("ole32", .when(platforms: [.windows])),
        .linkedLibrary("advapi32", .when(platforms: [.windows])),
        .linkedLibrary("winmm", .when(platforms: [.windows])),
        .linkedLibrary("runtimeobject", .when(platforms: [.windows])),
        .linkedLibrary("shcore", .when(platforms: [.windows])),
      ]),
    .target(
      name: "VibeDesktopSpeech",
      dependencies: [
        "CWhisper", "CDesktopAudio", "VibeApplication", "VibeProcess",
        .product(name: "Crypto", package: "swift-crypto"),
      ]),
    .testTarget(
      name: "VibeDesktopSpeechTests",
      dependencies: ["VibeDesktopSpeech", "VibeApplication", "VibePresentation"],
      exclude: ["Fixtures"]),
  ]
  // VibeTerminal (#501): the local session and its supervisor — a pseudo terminal on Linux as on
  // the Mac, a pseudo console on Windows — and the terminal host (#502), on a socket on Linux and a
  // named pipe on Windows. What only the Mac has stays out: Full Disk Access, and the inspection of
  // a shell's jobs through `sysctl`.
  let macOnlyTerminalFiles = ["CurrentFullDiskAccess.swift", "DarwinShellProcessInspector.swift"]
  // Windows has no file descriptor on its pseudo console: the session reads and writes its pipes
  // from threads of its own (PseudoConsole.swift).
  #if os(Windows)
    let posixTerminalFiles = [
      "PseudoTerminal.swift", "PTYTerminalSession.swift", "TerminalInputWriter.swift",
      "TerminalOutputReader.swift", "ControllingTerminal.swift",
    ]
  #else
    let posixTerminalFiles: [String] = []
  #endif
  for target in package.targets where target.name == "VibeAgentsTests" {
    target.dependencies.append("VibeStandInAgentFixture")
  }
  for target in package.targets where target.name == "VibeTerminal" {
    target.exclude += macOnlyTerminalFiles + posixTerminalFiles
  }
  for target in package.targets where target.name == "VibeTerminalTests" {
    // The Mac's TCC and `sysctl`.
    target.exclude += ["HostFullDiskAccessTests.swift", "ShellProcessInspectorTests.swift"]
    #if os(Windows)
      // Their scripts are `/bin/sh`'s; PseudoConsoleSessionTests checks the same with cmd.exe and
      // PowerShell, and WindowsTerminalHostTests the host (#502).
      target.exclude += [
        "LoginShellTests.swift", "PTYTerminalSessionTests.swift",
        "PTYTerminalSupervisorTests.swift",
        "TerminalLaunchFailureTests.swift", "TerminalOutputReaderTests.swift",
        "TerminalHostTests.swift",
      ]
    #endif
  }
  // VibeBrowser (#506): the tabs, their rules and what is kept of them. The engine is the
  // application's — WebView2, WebKitGTK —, behind `BrowserEngine`; WebKit's stays the Mac's, and
  // with it what an agent does to a device of the Mac. The web view's own tools (#507) and the
  // channel an agent reaches them through (#505) are there.
  for target in package.targets where target.name == "VibeBrowser" {
    target.dependencies = [
      "VibeAgentTools", "VibeApplication", "VibeDomain", "VibeProcess", "VibeTerminal",
      .product(name: "Crypto", package: "swift-crypto"),
    ]
    target.exclude += [
      "BrowserDownloads.swift", "BrowserLinkGestures.swift",
      "BrowserWebConfiguration.swift", "BrowserWorkspace+WebKit.swift", "JSONValue+WebKit.swift",
      "PageRenderingWatch.swift",
      "WebKitPage.swift", "BrowserPageFind.swift",
    ]
  }
  // Its tests that drive a page do so over WebKit; the interface proof drives them over the
  // application's engines (#507).
  for target in package.targets where target.name == "VibeBrowserTests" {
    target.exclude += [
      "BrowserAgentEffectsTests.swift", "BrowserAsideTests.swift",
      "BrowserLinkGestureTests.swift", "BrowserMediaCaptureTests.swift",
      "BrowserPageFindTests.swift", "BrowserPageTextTests.swift",
      "BrowserToolsTests.swift", "GPUProcessRecoveryTests.swift", "ParkingWindowTests.swift",
      "TestPageServer.swift", "TicketPageReadingTests.swift",
    ]
  }
  // VibeAvatar (#510): its images are read and written by the system, WIC on Windows and gdk-pixbuf
  // on Linux, where the Mac has ImageIO.
  package.targets.append(
    .target(
      name: "CDesktopImages",
      linkerSettings: [
        .linkedLibrary("windowscodecs", .when(platforms: [.windows])),
        .linkedLibrary("ole32", .when(platforms: [.windows])),
        .linkedLibrary("uuid", .when(platforms: [.windows])),
      ]))
  for target in package.targets where target.name == "VibeAvatar" {
    target.dependencies.append("CDesktopImages")
  }
  #if os(Linux)
    // GTK's own image reader, which its development package brings: `libgdk-pixbuf-2.0-dev`.
    package.targets.append(
      .systemLibrary(
        name: "CGdkPixbuf", pkgConfig: "gdk-pixbuf-2.0",
        providers: [.apt(["libgdk-pixbuf-2.0-dev"])]))
    for target in package.targets where target.name == "CDesktopImages" {
      target.dependencies.append("CGdkPixbuf")
    }
  #endif
  // VibePersistence (#488): sounds, pictures and fonts are read by Apple's frameworks, behind ports
  // whose Windows and Linux implementations came with #509; those of the sounds are in
  // VibeDesktopSpeech (#508). The tests drawing their fixtures with AppKit stay on the Mac.
  for target in package.targets where target.name == "VibePersistence" {
    target.exclude += [
      "AudioFileAlertSoundDecoder.swift"
    ]
  }
  // Its tests read the catalogs as the application does outside the Mac.
  for target in package.targets where target.name == "VibeLocalizationTesting" {
    target.dependencies.append("VibeLocalizationCompat")
  }
  for target in package.targets where target.name == "VibePersistenceTests" {
    target.exclude += [
      "FileThemeImageStoreTests.swift", "GoogleThemeFontsTests.swift", "ProjectIconTests.swift",
      "ThemeImportTests.swift",
    ]
  }
  #if os(Linux)
    // The Secret Service's client, a library of the system: `libsecret-1-dev` to build.
    package.targets.append(
      .systemLibrary(
        name: "CLibsecret", pkgConfig: "libsecret-1", providers: [.apt(["libsecret-1-dev"])]))
    for target in package.targets where target.name == "VibePersistence" {
      target.dependencies.append("CLibsecret")
    }
  #endif

  // Foundation has no string catalogs outside Apple's platforms (#483): the modules whose text is
  // translated take the same API from VibeLocalizationCompat, which reads the catalogs that
  // Scripts/compile-xcstrings.py compiles next to the executable.
  let translatedOutsideMac: Set<String> = [
    "VibeDomain", "VibeApplication", "VibePersistence", "VibeGit", "VibeAgents", "VibePresentation",
    "VibeTerminal", "VibeConversationDocument",
  ]
  for target in package.targets where translatedOutsideMac.contains(target.name) {
    target.dependencies.append("VibeLocalizationCompat")
  }
  package.targets += [
    .target(name: "VibeLocalizationCompat"),
    .testTarget(
      name: "VibeLocalizationCompatTests", dependencies: ["VibeLocalizationCompat", "VibeDomain"]),
  ]
#endif
