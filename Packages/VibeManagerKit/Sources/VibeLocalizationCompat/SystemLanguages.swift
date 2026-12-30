#if !canImport(Darwin)
  import Foundation

  #if os(Windows)
    import WinSDK
  #endif

  /// The languages the user asks for, most wanted first, as the system names them.
  public enum SystemLanguages {
    public static func preferred() -> [String] {
      #if os(Windows)
        windows()
      #else
        posix(ProcessInfo.processInfo.environment)
      #endif
    }

    /// The languages of a POSIX environment: the list of `LANGUAGE`, then the first of `LC_ALL`,
    /// `LC_MESSAGES` and `LANG`, as gettext reads them. `C` and `POSIX` ask for no language.
    public static func posix(_ environment: [String: String]) -> [String] {
      let list = (environment["LANGUAGE"] ?? "").split(separator: ":").map(String.init)
      let locale = ["LC_ALL", "LC_MESSAGES", "LANG"].lazy.compactMap { environment[$0] }
        .first { !$0.isEmpty }
      return (list + (locale.map { [$0] } ?? [])).filter { $0 != "C" && $0 != "POSIX" }
    }

    #if os(Windows)
      /// The display languages of the user's account, from Windows' own setting.
      private static func windows() -> [String] {
        let flags = DWORD(MUI_LANGUAGE_NAME)
        var count: ULONG = 0
        var length: ULONG = 0
        guard GetUserPreferredUILanguages(flags, &count, nil, &length), length > 0 else {
          return []
        }
        var buffer = [WCHAR](repeating: 0, count: Int(length))
        guard GetUserPreferredUILanguages(flags, &count, &buffer, &length) else { return [] }
        // A list of names each ended by a null, the whole list by another.
        return buffer.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
      }
    #endif
  }

  /// Picks, among the languages of the catalogs, the one a list of preferred languages asks for.
  public enum LanguageMatching {
    /// The first of `preferred` that `available` has — the exact language and region, else the
    /// language alone, else the same language in another region — or `fallback`.
    public static func best(
      for preferred: [String], among available: Set<String>, fallback: String
    ) -> String {
      for wanted in preferred.map(normalized) where !wanted.isEmpty {
        if let match = match(wanted, among: available) { return match }
      }
      return fallback
    }

    /// The first of `preferred` that reads in `language`, one of `available`, and names a region:
    /// `en-GB` for `en`. `language` itself when none does.
    static func regional(
      _ language: String, for preferred: [String], among available: Set<String>
    ) -> String {
      preferred.map(normalized).first {
        $0.contains("-") && match($0, among: available) == language
      } ?? language
    }

    /// `fr-FR` for `fr_FR.UTF-8@euro`: a POSIX locale written as a language tag.
    static func normalized(_ name: String) -> String {
      let tag = name.prefix { $0 != "." && $0 != "@" }
      return tag.replacingOccurrences(of: "_", with: "-")
    }

    private static func match(_ wanted: String, among available: Set<String>) -> String? {
      let lowercased = Dictionary(
        available.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
      let parts = wanted.lowercased().split(separator: "-").map(String.init)
      guard let language = parts.first else { return nil }
      if let exact = lowercased[parts.joined(separator: "-")] { return exact }
      if language == "zh", let chinese = chinese(parts.dropFirst(), among: lowercased) {
        return chinese
      }
      if let alone = lowercased[language] { return alone }
      return available.sorted().first { $0.lowercased().hasPrefix(language + "-") }
    }

    /// Chinese is written in a script, not a region: Traditional in Taiwan, Hong Kong and Macao,
    /// Simplified elsewhere.
    private static func chinese(
      _ subtags: ArraySlice<String>, among available: [String: String]
    ) -> String? {
      let traditional = subtags.contains { ["hant", "tw", "hk", "mo"].contains($0) }
      return available[traditional ? "zh-hant" : "zh-hans"]
    }
  }
#endif
