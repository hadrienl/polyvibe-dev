import Foundation
import VibeApplication
import VibeDomain

/// Settings › Voice on Windows and Linux (#511): the Mac's page (`DictationSettingsView`) as rows.
/// The names of the voices are the Mac's model's: Windows reads with its own and Linux with Piper's,
/// chosen by the language, and the page offers the language alone.
extension SettingsForm {
  static func voice(_ model: AppModel) -> [SettingsFormSection] {
    var sections: [SettingsFormSection] = []
    if let dictation = model.dictation { sections += self.dictation(dictation) }
    if let readAloud = model.readAloud { sections.append(reading(readAloud)) }
    return sections
  }

  private static func dictation(_ dictation: DictationController) -> [SettingsFormSection] {
    let isIdle = dictation.phase == .idle
    return [
      SettingsFormSection(
        id: "speech-model",
        title: .localized(
          LocalizedStringResource(
            "Speech Model", bundle: .module, comment: "A section of Settings › Voice.")),
        rows: [
          SettingsRow(
            id: "speech-variant",
            title: .localized(LocalizedStringResource("Model", bundle: .module)),
            detail: .localized(
              LocalizedStringResource(
                """
                Large understands technical words and every language best. Small is lighter and \
                faster, for a computer with little memory or an older processor.
                """,
                bundle: .module)),
            isEnabled: isIdle,
            control: .choice(
              selection: dictation.settings.variant.rawValue,
              options: DictationModelVariant.allCases.map {
                SettingsOption(id: $0.rawValue, title: .verbatim(name(of: $0)))
              },
              set: { id in
                guard let variant = DictationModelVariant(rawValue: id) else { return }
                dictation.settings.variant = variant
              }))
        ] + DictationModelVariant.allCases.map { modelRow($0, of: dictation) },
        footer: .localized(
          LocalizedStringResource(
            """
            Dictation runs on this computer, with Whisper: what you say is never sent anywhere. A \
            model is downloaded once, from Hugging Face, the first time you dictate.
            """,
            bundle: .module))),
      SettingsFormSection(
        id: "speech-language", title: nil,
        rows: [
          SettingsRow(
            id: "dictation-language",
            title: .localized(
              LocalizedStringResource(
                "Language", bundle: .module, comment: "The language dictated.")),
            detail: .localized(
              LocalizedStringResource(
                "Automatic tells the language from what it hears. Choose one if it guesses wrong.",
                bundle: .module)),
            control: .choice(
              selection: dictation.settings.language ?? "",
              options: [
                SettingsOption(
                  id: "",
                  title: .localized(LocalizedStringResource("Automatic", bundle: .module)))
              ] + languages(DictationSettings.languages),
              set: { dictation.settings.language = $0.isEmpty ? nil : $0 }))
        ]),
    ]
  }

  /// A model: what it weighs, downloaded or not, and the way to download or delete it.
  private static func modelRow(
    _ variant: DictationModelVariant, of dictation: DictationController
  ) -> SettingsRow {
    let isSelected = dictation.settings.variant == variant
    let isIdle = dictation.phase == .idle
    let detail: LocalizedStringResource
    var control = SettingsRow.Control.text
    var buttons: [SettingsButton] = []
    if let size = dictation.installedSizes[variant] {
      detail = LocalizedStringResource("Downloaded · \(bytes(size)) on disk", bundle: .module)
      buttons.append(
        SettingsButton(
          id: "delete", title: .localized(LocalizedStringResource("Delete", bundle: .module)),
          isEnabled: isIdle
        ) { Task { await dictation.removeModel(variant) } })
    } else {
      let failed = isSelected && dictation.owner == nil && dictation.problem == .downloadFailed
      detail =
        failed
        ? LocalizedStringResource(
          "The download failed. Check the connection and try again.", bundle: .module)
        : LocalizedStringResource(
          "Not downloaded · \(bytes(variant.downloadSize))", bundle: .module)
      if isSelected, case .downloading(let fraction) = dictation.phase {
        control = .value(
          .verbatim(fraction.formatted(.percent.precision(.fractionLength(0)).locale(.interface))))
        buttons.append(
          SettingsButton(id: "cancel", title: cancelTitle) { dictation.cancel() })
      } else if isSelected, dictation.phase == .preparing {
        control = .value(.verbatim("…"))
      } else if isSelected {
        buttons.append(
          SettingsButton(
            id: "download",
            title: .localized(
              LocalizedStringResource(
                "Download", bundle: .module, comment: "Downloads a speech model.")),
            isEnabled: isIdle
          ) { dictation.downloadSelectedModel() })
      }
    }
    return SettingsRow(
      id: "model-\(variant.rawValue)", title: .verbatim(name(of: variant)),
      detail: .localized(detail), control: control, buttons: buttons)
  }

  private static func reading(_ readAloud: ReadAloudController) -> SettingsFormSection {
    SettingsFormSection(
      id: "reading-aloud",
      title: .localized(
        LocalizedStringResource(
          "Reading Aloud", bundle: .module, comment: "A section of Settings › Voice.")),
      rows: [
        SettingsRow(
          id: "reading-language",
          title: .localized(
            LocalizedStringResource("Language", bundle: .module, comment: "The language dictated.")),
          // The download under way is the voice of this language.
          isEnabled: readAloud.program == nil || !isDownloading(readAloud),
          control: .choice(
            selection: readAloud.settings.language.code,
            options: languages(readAloud.languages.map(\.code)),
            set: { code in
              guard let language = SpeechLanguage.allCases.first(where: { $0.code == code })
              else { return }
              readAloud.settings.language = language
            }))
      ] + (readAloud.program.map { [programRow($0, of: readAloud)] } ?? []),
      footer: .localized(readAloud.program.map(programFooter) ?? systemFooter))
  }

  private static var systemFooter: LocalizedStringResource {
    LocalizedStringResource(
      """
      Click ▶ under an answer of the agent to hear it, in the system's own voice for this \
      language: nothing is sent anywhere.
      """,
      bundle: .module)
  }

  private static func programFooter(_ program: SpeechProgram) -> LocalizedStringResource {
    LocalizedStringResource(
      """
      Click ▶ under an answer of the agent to hear it. \(program.name) reads it on this computer: \
      nothing is sent anywhere. It is a separate program, under the \(program.license) licence, \
      downloaded with its voice from \(program.sources) once you click Download.
      """,
      bundle: .module)
  }

  private static func isDownloading(_ readAloud: ReadAloudController) -> Bool {
    switch readAloud.phase {
    case .downloading, .preparing: true
    case .idle, .loading, .reading: false
    }
  }

  /// The program that reads, where it is not the system's (#511): its voice and the voice's licence,
  /// what the download weighs before it is asked for, and the way to delete it.
  private static func programRow(
    _ program: SpeechProgram, of readAloud: ReadAloudController
  ) -> SettingsRow {
    let detail: LocalizedStringResource
    var control = SettingsRow.Control.text
    var buttons: [SettingsButton] = []
    let cancel = SettingsButton(id: "cancel", title: cancelTitle) { readAloud.cancelDownload() }
    if let missing = program.missing {
      detail = LocalizedStringResource(
        "Not found on this computer: \(missing). Install one of these versions, then open Polyvibe again.",
        bundle: .module)
    } else if let size = readAloud.installedSize {
      detail = LocalizedStringResource("Downloaded · \(bytes(size)) on disk", bundle: .module)
    } else {
      detail =
        readAloud.problem == .downloadFailed
        ? LocalizedStringResource(
          "The download failed. Check the connection and try again.", bundle: .module)
        : LocalizedStringResource(
          "Not downloaded · \(bytes(readAloud.downloadSize))", bundle: .module)
      switch readAloud.phase {
      case .downloading(let fraction):
        control = .value(
          .verbatim(fraction.formatted(.percent.precision(.fractionLength(0)).locale(.interface))))
        buttons.append(cancel)
      case .preparing:
        control = .value(.verbatim("…"))
        buttons.append(cancel)
      case .idle, .loading, .reading:
        buttons.append(
          SettingsButton(
            id: "download",
            title: .localized(
              LocalizedStringResource(
                "Download", bundle: .module, comment: "Downloads a speech model.")),
            isEnabled: readAloud.phase == .idle
          ) { readAloud.downloadModel() })
      }
    }
    // Whatever is on the disk can be deleted, even where nothing can read with it any more.
    if readAloud.storedSize != nil, !isDownloading(readAloud) {
      buttons.append(
        SettingsButton(
          id: "delete", title: .localized(LocalizedStringResource("Delete", bundle: .module)),
          isEnabled: readAloud.phase == .idle
        ) { Task { await readAloud.removeModel() } })
    }
    return SettingsRow(
      id: "reading-program",
      title: .verbatim([program.name, program.voice].compactMap { $0 }.joined(separator: " · ")),
      detail: .localized(detail), control: control, buttons: buttons)
  }

  /// Its name as Whisper's authors give it: not translated.
  private static func name(of variant: DictationModelVariant) -> String {
    switch variant {
    case .small: "Whisper Small"
    case .largeTurbo: "Whisper Large v3 Turbo"
    }
  }

  private static func bytes(_ count: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
  }

  /// Languages by their codes, named in the user's language, in its alphabetical order.
  private static func languages(_ codes: [String]) -> [SettingsOption] {
    codes
      .map { ($0, Locale.interface.localizedString(forLanguageCode: $0) ?? $0) }
      .map { (code: $0.0, name: $0.1.prefix(1).uppercased() + $0.1.dropFirst()) }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      .map { SettingsOption(id: $0.code, title: .verbatim($0.name)) }
  }
}
