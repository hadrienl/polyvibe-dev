#if !canImport(Darwin)
  import Foundation
  import Synchronization

  /// Translates the package's texts outside Apple's platforms (#483), from the catalogs
  /// `Scripts/compile-xcstrings.py` compiled into the resources folder of the executable.
  ///
  /// It does what Foundation does on the Mac: the text of the user's language, else English, else
  /// the key itself; the plural variant chosen by the first integer argument; each argument
  /// formatted in the resource's locale, an integer grouped by thousands. Nothing fails: a missing
  /// catalog or key reads in English.
  public enum PortableLocalization {
    /// The language the system asks for, among those the catalogs offer; English when it asks for
    /// none of them. Read once: the application follows the language it was started in, as on the
    /// Mac.
    public static let systemLanguage: String = {
      let available = CatalogStore.shared.availableLanguages()
      return LanguageMatching.best(
        for: SystemLanguages.preferred(), among: available, fallback: developmentLanguage)
    }()

    /// The locale dates are written in: `systemLanguage`, in the region the system asks for it in,
    /// as English has not the same dates in London and in New York.
    public static let systemLocale = Locale(
      identifier: LanguageMatching.regional(
        systemLanguage, for: SystemLanguages.preferred(),
        among: CatalogStore.shared.availableLanguages()))

    /// The language a text falls back to, and the one its key is written in.
    public static let developmentLanguage = "en"

    /// `resource` as the application shows it in `language`, a language of the catalogs (`"fr"`,
    /// `"pt-BR"`).
    public static func string(_ resource: LocalizedStringResource, language: String) -> String {
      let value = resource.defaultValue
      let pattern = text(of: resource, language: language)
      guard !value.arguments.isEmpty else { return pattern ?? value.key }
      let arguments = value.arguments.map {
        rendered($0, language: language, locale: resource.locale)
      }
      return FormatString.format(pattern ?? value.key, arguments)
    }

    /// The text of `resource`'s key in `language`, else in English; a plural variant is chosen by
    /// its first integer argument, with the rules of the language it was found in.
    private static func text(of resource: LocalizedStringResource, language: String) -> String? {
      guard case .target(let target) = resource.bundle else { return nil }
      for candidate in [language, developmentLanguage] {
        guard
          let entry = CatalogStore.shared.entry(
            resource.key, target: target, table: resource.table, language: candidate)
        else { continue }
        switch entry {
        case .text(let text):
          return text
        case .plural(let variants):
          let count = resource.defaultValue.arguments.lazy.compactMap(\.integerValue).first ?? 0
          let category = PluralRules.category(of: count, in: candidate)
          return variants[category] ?? variants["other"]
        }
      }
      return nil
    }

    private static func rendered(
      _ argument: String.LocalizationValue.Argument, language: String, locale: Locale
    ) -> String {
      switch argument {
      case .string(let string): string
      case .signedInteger(let value): value.formatted(.number.locale(locale))
      case .unsignedInteger(let value): value.formatted(.number.locale(locale))
      // `%f` and `%lf`: six decimals, grouped, as Foundation prints them; no catalog asks for
      // another precision.
      case .double(let value): value.formatted(.number.precision(.fractionLength(6)).locale(locale))
      case .resource(let resource): string(resource, language: language)
      }
    }
  }

  extension String.LocalizationValue.Argument {
    /// The value a plural variant is chosen by.
    fileprivate var integerValue: Int64? {
      switch self {
      case .signedInteger(let value): value
      case .unsignedInteger(let value): Int64(clamping: value)
      default: nil
      }
    }
  }

  /// One string of a catalog in one language.
  enum CatalogEntry: Sendable, Equatable {
    case text(String)
    /// The variants by plural category: `one`, `few`, `other`…
    case plural([String: String])
  }

  /// The compiled catalogs, read on first use and kept.
  final class CatalogStore: Sendable {
    static let shared = CatalogStore(folders: CatalogStore.resourceFolders())

    private let folders: [URL]
    /// Each file read, by name; `nil` for one that does not exist or cannot be read.
    private let tables = Mutex<[String: [String: CatalogEntry]?]>([:])

    init(folders: [URL]) {
      self.folders = folders
    }

    /// Where the executable keeps its resources: its bundle's, and its own folder, which is the
    /// same for an executable outside any bundle.
    static func resourceFolders() -> [URL] {
      var folders: [URL] = []
      if let resources = Bundle.main.resourceURL { folders.append(resources) }
      if let executable = Bundle.main.executableURL {
        folders.append(executable.deletingLastPathComponent())
      }
      return folders.reduce(into: []) { unique, folder in
        if !unique.contains(folder.standardizedFileURL) {
          unique.append(folder.standardizedFileURL)
        }
      }
    }

    func entry(_ key: String, target: String, table: String?, language: String) -> CatalogEntry? {
      let prefix = table.map { $0 == "Localizable" ? target : "\(target).\($0)" } ?? target
      let name = "\(prefix).\(language).json"
      return tables.withLock { tables in
        if let loaded = tables[name] { return loaded?[key] }
        let loaded = load(name)
        tables[name] = loaded
        return loaded?[key]
      }
    }

    /// Every language some catalog is compiled in: the last part of `<target>.<language>.json`.
    func availableLanguages() -> Set<String> {
      var languages: Set<String> = []
      for folder in folders {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(".json") {
          let parts = name.dropLast(".json".count).split(separator: ".")
          if parts.count >= 2, let language = parts.last { languages.insert(String(language)) }
        }
      }
      return languages
    }

    private func load(_ name: String) -> [String: CatalogEntry]? {
      for folder in folders {
        guard
          let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { continue }
        var entries: [String: CatalogEntry] = [:]
        for (key, value) in object {
          if let text = value as? String {
            entries[key] = .text(text)
          } else if let variants = value as? [String: String] {
            entries[key] = .plural(variants)
          }
        }
        return entries
      }
      return nil
    }
  }
#endif
