#if !canImport(Darwin)
  /// The plural category of a whole number in a language of the application, after Unicode CLDR:
  /// the variant of a catalog's string that Foundation would choose on the Mac
  /// (`docs/localization.md` lists the categories of each language).
  enum PluralRules {
    static func category(of count: Int64, in language: String) -> String {
      let n = count.magnitude
      let lastDigit = n % 10
      let lastTwo = n % 100
      // French, Spanish, Italian and Portuguese say “de” after a round million: « 1 000 000 de
      // fichiers ».
      let roundMillion = n != 0 && n % 1_000_000 == 0
      switch baseLanguage(language) {
      case "ja", "ko", "zh":
        return "other"
      case "fr", "pt":
        if n <= 1 { return "one" }
        return roundMillion ? "many" : "other"
      case "es", "it":
        if n == 1 { return "one" }
        return roundMillion ? "many" : "other"
      case "hi":
        return n <= 1 ? "one" : "other"
      case "ru", "uk":
        if lastDigit == 1, lastTwo != 11 { return "one" }
        if (2...4).contains(lastDigit), !(12...14).contains(lastTwo) { return "few" }
        return "many"
      case "pl":
        if n == 1 { return "one" }
        if (2...4).contains(lastDigit), !(12...14).contains(lastTwo) { return "few" }
        return "many"
      case "ar":
        switch n {
        case 0: return "zero"
        case 1: return "one"
        case 2: return "two"
        default:
          if (3...10).contains(lastTwo) { return "few" }
          if (11...99).contains(lastTwo) { return "many" }
          return "other"
        }
      default:
        // English, German, Dutch, Turkish, and any language not listed.
        return n == 1 ? "one" : "other"
      }
    }

    /// `pt` for `pt-BR`, `zh` for `zh-Hans`.
    private static func baseLanguage(_ language: String) -> Substring {
      language.split(separator: "-").first ?? Substring(language)
    }
  }
#endif
