#if !canImport(Darwin)
  import Foundation

  /// Foundation's `LocalizedStringResource`, which only Apple's platforms have (#483): a text to
  /// translate, the catalog it is in, and the locale its arguments are formatted in. It is
  /// translated when `String(localized:)` resolves it, in the language of the system.
  public struct LocalizedStringResource: Sendable, Hashable, ExpressibleByStringInterpolation {
    /// Where a resource's catalog is.
    public enum BundleDescription: Sendable, Hashable {
      /// The application's own catalog. None exists outside the Mac: the text is its key.
      case main
      /// The catalog of a target of the package, compiled by `Scripts/compile-xcstrings.py` into
      /// `<target>.<language>.json`. Each module's `.module` names its own.
      case target(String)
    }

    public var key: String
    public var defaultValue: String.LocalizationValue
    public var table: String?
    public var locale: Locale
    public var bundle: BundleDescription

    public init(
      _ keyAndValue: String.LocalizationValue, table: String? = nil,
      locale: Locale = PortableLocalization.systemLocale,
      bundle: BundleDescription = .main, comment _: StaticString? = nil
    ) {
      self.init(
        key: keyAndValue.key, defaultValue: keyAndValue, table: table, locale: locale,
        bundle: bundle)
    }

    public init(
      _ key: StaticString, defaultValue: String.LocalizationValue, table: String? = nil,
      locale: Locale = PortableLocalization.systemLocale, bundle: BundleDescription = .main,
      comment _: StaticString? = nil
    ) {
      self.init(
        key: key.description, defaultValue: defaultValue, table: table, locale: locale,
        bundle: bundle)
    }

    public init(stringLiteral value: String) {
      self.init(String.LocalizationValue(value))
    }

    public init(stringInterpolation: String.LocalizationValue.StringInterpolation) {
      self.init(String.LocalizationValue(stringInterpolation: stringInterpolation))
    }

    private init(
      key: String, defaultValue: String.LocalizationValue, table: String?, locale: Locale,
      bundle: BundleDescription
    ) {
      self.key = key
      self.defaultValue = defaultValue
      self.table = table
      self.locale = locale
      self.bundle = bundle
    }
  }

  extension String {
    /// `keyAndValue` in the language of the system, from the catalog `bundle` names; its arguments
    /// formatted in `locale`. A key no catalog has reads in English.
    public init(
      localized keyAndValue: String.LocalizationValue, table: String? = nil,
      bundle: LocalizedStringResource.BundleDescription? = nil,
      locale: Locale = PortableLocalization.systemLocale,
      comment _: StaticString? = nil
    ) {
      self = PortableLocalization.string(
        LocalizedStringResource(
          keyAndValue, table: table, locale: locale, bundle: bundle ?? .main),
        language: PortableLocalization.systemLanguage)
    }

    /// The text of `key` in the language of the system, `defaultValue` when no catalog has it.
    public init(
      localized key: StaticString, defaultValue: String.LocalizationValue, table: String? = nil,
      bundle: LocalizedStringResource.BundleDescription? = nil,
      locale: Locale = PortableLocalization.systemLocale,
      comment _: StaticString? = nil
    ) {
      self = PortableLocalization.string(
        LocalizedStringResource(
          key, defaultValue: defaultValue, table: table, locale: locale, bundle: bundle ?? .main),
        language: PortableLocalization.systemLanguage)
    }

    /// `resource` in the language of the system.
    @_disfavoredOverload
    public init(localized resource: LocalizedStringResource) {
      self = PortableLocalization.string(resource, language: PortableLocalization.systemLanguage)
    }
  }
#endif
