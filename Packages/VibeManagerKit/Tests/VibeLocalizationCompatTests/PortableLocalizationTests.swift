#if !canImport(Darwin)
  import Foundation
  import Testing
  import VibeDomain
  @testable import VibeLocalizationCompat

  /// The catalogs of the package, compiled by `Scripts/compile-xcstrings.py` into the folder of the
  /// test executable, read in French and in English outside the Mac (#483).
  @Suite("The package's text outside the Mac")
  struct PortableLocalizationTests {
    /// What each kind of string reads in a language: the same four the ticket asks for.
    struct Expected: Sendable, CustomTestStringConvertible {
      let language: String
      let simple: String
      let interpolated: String
      let singular: String
      let plural: String
      let zero: String
      var testDescription: String { language }
    }

    static let english = Expected(
      language: "en", simple: "A name is required.",
      interpolated: "The agent codex is not registered any more.", singular: "1 branch",
      plural: "2 branches", zero: "0 branches")
    static let french = Expected(
      language: "fr", simple: "Un nom est obligatoire.",
      interpolated: "L’agent codex n’est plus enregistré.", singular: "1 branche",
      plural: "2 branches", zero: "0 branche")

    static let simple = LocalizedStringResource(
      "A name is required.", bundle: .target("VibeDomain"))
    static func interpolated(_ id: String) -> LocalizedStringResource {
      LocalizedStringResource(
        "The agent \(id) is not registered any more.", bundle: .target("VibeDomain"))
    }
    static func branches(_ count: Int) -> LocalizedStringResource {
      LocalizedStringResource("\(count) branches", bundle: .target("VibeApplication"))
    }
    static let missing = LocalizedStringResource(
      "No catalog has \(3) of these, at \("100%")", bundle: .target("VibeDomain"))

    @Test(
      "A simple, an interpolated and a plural string read in the language asked for",
      arguments: [english, french])
    func explicitLanguage(_ expected: Expected) {
      let language = expected.language
      #expect(PortableLocalization.string(Self.simple, language: language) == expected.simple)
      #expect(
        PortableLocalization.string(Self.interpolated("codex"), language: language)
          == expected.interpolated)
      #expect(
        PortableLocalization.string(Self.branches(1), language: language) == expected.singular)
      #expect(PortableLocalization.string(Self.branches(2), language: language) == expected.plural)
      #expect(PortableLocalization.string(Self.branches(0), language: language) == expected.zero)
    }

    @Test("A key no catalog has reads in English, its arguments in place", arguments: ["en", "fr"])
    func missingKey(_ language: String) {
      #expect(
        PortableLocalization.string(Self.missing, language: language)
          == "No catalog has 3 of these, at 100%")
      let noCatalog = LocalizedStringResource("Session name", bundle: .target("NoSuchTarget"))
      #expect(PortableLocalization.string(noCatalog, language: language) == "Session name")
      #expect(PortableLocalization.string("100% plain", language: language) == "100% plain")
    }

    @Test("A key of its own reads its default value where no catalog has it")
    func defaultValue() {
      let resource = LocalizedStringResource(
        "no.such.key", defaultValue: "Resumed \(2) times", bundle: .target("VibeDomain"))
      #expect(PortableLocalization.string(resource, language: "fr") == "Resumed 2 times")
      #expect(resource.key == "no.such.key")
    }

    @Test("A text with arguments is keyed as the catalogs key it")
    func keys() {
      let count = 3
      let name = "x"
      let value: String.LocalizationValue = "\(count) of \(name), 50%"
      #expect(value.key == "%lld of %@, 50%%")
      #expect(String.LocalizationValue("50%").key == "50%")
      let numbers: String.LocalizationValue = "\(UInt(1)) \(Int32(2)) \(2.5)"
      #expect(numbers.key == "%llu %d %lf")
    }

    @Test("The domain's own text reads in the language of the system")
    func systemLanguageThroughModule() {
      let language = PortableLocalization.systemLanguage
      #expect(CatalogStore.shared.availableLanguages().contains(language))
      // Through the domain's own code, which names its module's catalog with `.module`.
      #expect(
        SessionDraftIssue.nameMissing.message
          == PortableLocalization.string(Self.simple, language: language))
      #expect(
        SessionDraftIssue.agentUnknown("codex").message
          == PortableLocalization.string(Self.interpolated("codex"), language: language))
    }

    /// CI says which language the system asks for: Linux runs the tests once with
    /// `LANG=fr_FR.UTF-8`, once with `LANG=en_US.UTF-8`; Windows' runner is in English.
    @Test(
      "The application's language is the one the system asks for",
      .enabled(if: ProcessInfo.processInfo.environment["VIBE_EXPECTED_LANGUAGE"] != nil))
    func systemLanguage() throws {
      let language = ProcessInfo.processInfo.environment["VIBE_EXPECTED_LANGUAGE"]
      let expected = try #require([Self.english, Self.french].first { $0.language == language })
      #expect(PortableLocalization.systemLanguage == expected.language)
      #expect(SessionDraftIssue.nameMissing.message == expected.simple)
      #expect(SessionDraftIssue.agentUnknown("codex").message == expected.interpolated)
      #expect(String(localized: Self.branches(1)) == expected.singular)
      #expect(
        String(localized: "\(2) branches", bundle: .target("VibeApplication")) == expected.plural)
      #expect(
        String(localized: "No catalog has \(3) of these, at \("100%")", bundle: .module)
          == "No catalog has 3 of these, at 100%")
    }

    /// Foundation's current locale is English there whatever the system's is (#946).
    @Test(
      "Dates and lists are in the language of the texts",
      .enabled(if: ProcessInfo.processInfo.environment["VIBE_EXPECTED_LANGUAGE"] != nil))
    func interfaceLocale() throws {
      let language = try #require(ProcessInfo.processInfo.environment["VIBE_EXPECTED_LANGUAGE"])
      let isFrench = language == "fr"
      #expect(Locale.interface.language.languageCode?.identifier == language)
      // 15 October 2026 at noon UTC: in October in every time zone.
      let date = Date(timeIntervalSince1970: 1_792_065_600)
      #expect(
        date.interfaceText(date: .long, time: .omitted)
          .contains(isFrench ? "octobre" : "October"))
      #expect(
        ["a", "b"].formatted(.list(type: .and).locale(.interface))
          == (isFrench ? "a et b" : "a and b"))
    }
  }

  extension LocalizedStringResource.BundleDescription {
    /// What `.module` reads in VibeDomain, for a missing key of that catalog.
    fileprivate static var module: Self { .target("VibeDomain") }
  }

  @Suite("A translated text's placeholders")
  struct FormatStringTests {
    @Test("Arguments go in order, or where their position says")
    func placeholders() {
      #expect(FormatString.format("%@ has %lld", ["a", "2"]) == "a has 2")
      #expect(FormatString.format("%2$@ before %1$@", ["one", "two"]) == "two before one")
      #expect(FormatString.format("%lld%% used", ["40"]) == "40% used")
    }

    @Test("A placeholder with no argument is kept as written")
    func missingArgument() {
      #expect(FormatString.format("%@ and %@", ["a"]) == "a and %@")
      #expect(FormatString.format("%3$@", ["a"]) == "%3$@")
      #expect(FormatString.format("100%", []) == "100%")
    }
  }

  @Suite("The plural categories of the application's languages")
  struct PluralRulesTests {
    @Test("Each language picks the category CLDR gives a count")
    func categories() {
      #expect(PluralRules.category(of: 0, in: "fr") == "one")
      #expect(PluralRules.category(of: 1_000_000, in: "fr") == "many")
      #expect(PluralRules.category(of: 0, in: "en") == "other")
      #expect(PluralRules.category(of: 0, in: "pt-BR") == "one")
      #expect(PluralRules.category(of: 22, in: "ru") == "few")
      #expect(PluralRules.category(of: 11, in: "uk") == "many")
      #expect(PluralRules.category(of: 21, in: "ru") == "one")
      #expect(PluralRules.category(of: 12, in: "pl") == "many")
      #expect(PluralRules.category(of: 23, in: "pl") == "few")
      #expect(PluralRules.category(of: 2, in: "ar") == "two")
      #expect(PluralRules.category(of: 105, in: "ar") == "few")
      #expect(PluralRules.category(of: 111, in: "ar") == "many")
      #expect(PluralRules.category(of: 100, in: "ar") == "other")
      #expect(PluralRules.category(of: 1, in: "zh-Hant") == "other")
    }
  }

  @Suite("The language the system asks for")
  struct SystemLanguagesTests {
    static let available: Set<String> = ["en", "fr", "pt-BR", "zh-Hans", "zh-Hant", "de"]

    @Test("Dates keep the region the system asks for the language in (#913)")
    func region() {
      func regional(_ language: String, _ preferred: [String]) -> String {
        LanguageMatching.regional(language, for: preferred, among: Self.available)
      }
      #expect(regional("en", ["en_GB.UTF-8"]) == "en-GB")
      #expect(regional("fr", ["fr", "fr_CA.UTF-8"]) == "fr-CA")
      #expect(regional("fr", ["fr", "en_US.UTF-8"]) == "fr")
      #expect(regional("zh-Hant", ["zh-CN", "zh-TW"]) == "zh-TW")
      #expect(regional("en", ["el-GR"]) == "en")
      #expect(regional("en", []) == "en")
    }

    @Test("LANGUAGE comes first, then LC_ALL, LC_MESSAGES and LANG")
    func posixOrder() {
      #expect(SystemLanguages.posix(["LANG": "fr_FR.UTF-8"]) == ["fr_FR.UTF-8"])
      #expect(
        SystemLanguages.posix(["LANG": "fr_FR.UTF-8", "LC_MESSAGES": "de_DE.UTF-8"])
          == ["de_DE.UTF-8"])
      #expect(
        SystemLanguages.posix(["LANG": "fr_FR", "LC_ALL": "en_US", "LANGUAGE": "pt_BR:de"])
          == ["pt_BR", "de", "en_US"])
      #expect(SystemLanguages.posix(["LANG": "C"]).isEmpty)
      #expect(SystemLanguages.posix([:]).isEmpty)
    }

    @Test(
      "A locale picks the language of the catalogs it names, English when none",
      arguments: [
        (["fr_FR.UTF-8"], "fr"), (["fr_CA"], "fr"), (["pt_PT"], "pt-BR"), (["pt_BR"], "pt-BR"),
        (["zh_TW.UTF-8"], "zh-Hant"), (["zh_CN"], "zh-Hans"), (["zh-Hant-HK"], "zh-Hant"),
        (["sv_SE", "de_DE"], "de"), (["sv_SE"], "en"), ([], "en"), (["de_DE@euro"], "de"),
      ])
    func matching(_ preferred: [String], _ expected: String) {
      #expect(
        LanguageMatching.best(for: preferred, among: Self.available, fallback: "en") == expected)
    }
  }
#endif
