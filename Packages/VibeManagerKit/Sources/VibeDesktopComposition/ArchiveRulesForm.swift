import Foundation
import Observation
import VibeApplication
import VibeDomain
import VibePresentation

/// The settings' page of the automatic archive (#405) outside the Mac: `ArchiveRulesSettingsView`
/// and `ArchiveRuleSheet` as rows, on the same models and in the Mac's words. The sheet that makes
/// or refines a rule opens in the page. Its test bench and the archive's reports (#408) are not
/// here.
@MainActor
@Observable
public final class ArchiveRulesForm {
  private let model: AppModel
  private let rules: ArchiveRulesModel
  private var sheet: ArchiveRuleSheetModel?

  init(model: AppModel, rules: ArchiveRulesModel) {
    self.model = model
    self.rules = rules
  }

  /// The page came on screen: what the rules ask of Git is read again.
  public func opened() async {
    if !rules.loaded { await rules.load() }
    await rules.refreshGitFacts()
  }

  public var sections: [SettingsFormSection] {
    [head] + (sheet.map { sections(of: $0) } ?? [ruleList, protectionList, notice])
  }

  /// Another page, or the window closed: an agent translating is stopped, the sheet stays.
  public func closed() {
    if sheet?.isGenerating == true { sheet?.cancel() }
  }

  /// Changes the rules, then reads again what they ask of Git: the numbers on their lines.
  private func change(_ work: @escaping @MainActor () async -> Void) {
    let rules = rules
    Task {
      await work()
      await rules.refreshGitFacts()
    }
  }

  private func text(_ resource: LocalizedStringResource) -> SettingsText { .localized(resource) }

  private func open(_ purpose: ArchiveRuleSheetModel.Purpose) {
    let model = model
    // A rule is saved without asking for the paragraph of its batches: nothing here shows one.
    let sheet = ArchiveRuleSheetModel(purpose: purpose, rules: rules) { model.archiveRuleContext() }
    if case .refine = purpose {} else { sheet.summarizes = false }
    self.sheet = sheet
    Task { await sheet.loadOptions() }
  }

  private func closeSheet() {
    if sheet?.isGenerating == true { sheet?.cancel() }
    sheet = nil
  }

  // MARK: - The rules

  private var head: SettingsFormSection {
    var rows = [
      SettingsRow(
        id: "head",
        title: text(
          LocalizedStringResource(
            """
            Rules, each described in a sentence, archive done sessions at the time they say. \
            Nothing is deleted, and a session where something runs is always skipped.
            """,
            bundle: .target("VibeUI"))), control: .text)
    ]
    if rules.problem == .unreadable {
      rows.append(
        SettingsRow(
          id: "unreadable",
          title: text(
            LocalizedStringResource(
              "The rules could not be read: they were written by a later version, or damaged. None runs.",
              bundle: .target("VibeUI"))), tone: .warning, control: .text))
    }
    return SettingsFormSection(id: "head", title: nil, rows: rows)
  }

  private var ruleList: SettingsFormSection {
    var rows = rules.lines.map(row)
    if rows.isEmpty {
      rows.append(
        SettingsRow(
          id: "none",
          title: text(
            LocalizedStringResource(
              "No rule yet. Describe one in a sentence: “Archive the red sessions on the 15th of the month.”",
              bundle: .target("VibeUI"))), control: .text))
    }
    rows.append(
      SettingsRow(
        id: "new-rule", title: .verbatim(""), control: .text,
        buttons: [
          SettingsButton(
            id: "new",
            title: text(LocalizedStringResource("New Rule…", bundle: .target("VibeUI"))),
            isEnabled: rules.problem != .unreadable,
            perform: { [weak self] in self?.open(.newRules) })
        ]))
    return SettingsFormSection(
      id: "rules", title: text(LocalizedStringResource("Rules", bundle: .target("VibeUI"))),
      rows: rows)
  }

  private func row(_ line: ArchiveRulesModel.Line) -> SettingsRow {
    let stored = line.stored
    let rules = rules
    func set(_ state: StoredArchiveRule.State) -> @MainActor () -> Void {
      { [weak self] in self?.change { await rules.setState(state, of: stored.id) } }
    }
    var buttons: [SettingsButton] = []
    if stored.rule != nil {
      if stored.state == .trial {
        buttons.append(
          SettingsButton(
            id: "on", title: text(LocalizedStringResource("Turn On", bundle: .target("VibeUI"))),
            perform: set(.active)))
      } else {
        buttons.append(
          SettingsButton(
            id: "try",
            title: text(LocalizedStringResource("Try First", bundle: .target("VibeUI"))),
            perform: set(.trial)))
      }
    }
    buttons += [
      SettingsButton(
        id: "refine",
        title: stored.rule == nil
          ? text(LocalizedStringResource("Redo…", bundle: .target("VibeUI")))
          : text(LocalizedStringResource("Refine…", bundle: .target("VibeUI"))),
        perform: { [weak self] in self?.open(.refine(stored)) }),
      SettingsButton(
        id: "delete", title: text(LocalizedStringResource("Delete", bundle: .target("VibeUI"))),
        perform: { [weak self] in self?.change { await rules.remove(rule: stored.id) } }),
    ]
    guard let rule = stored.rule else {
      return SettingsRow(
        id: "rule-\(stored.id)",
        title: text(
          LocalizedStringResource(
            "This rule no longer reads with this version of the application. Describe it again to redo it.",
            bundle: .target("VibeUI"))),
        detail: .verbatim(stored.sentence), tone: .warning, control: .text, buttons: buttons)
    }
    let badge =
      stored.state == .trial
      ? " · " + String(localized: "On Trial", bundle: .target("VibeUI")) : ""
    let detail = [line.explanation, nextText(line), lastText(stored)].compactMap { $0 }
    return SettingsRow(
      id: "rule-\(stored.id)", title: .verbatim(rule.name + badge),
      detail: .verbatim(detail.joined(separator: "\n")),
      control: .toggle(
        isOn: stored.state != .paused, set: { set($0 ? .active : .paused)() }),
      buttons: buttons)
  }

  private func nextText(_ line: ArchiveRulesModel.Line) -> String {
    guard line.stored.runs else {
      return String(localized: "No next time", bundle: .target("VibeUI"))
    }
    let count = line.wouldArchive
    guard let next = line.next else {
      return String(localized: "Continuously · \(count) sessions", bundle: .target("VibeUI"))
    }
    let date = next.formatted(
      .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute().locale(.interface))
    return line.stored.state == .trial
      ? String(
        localized: "Next: \(date) · dry run, \(count) sessions", bundle: .target("VibeUI"))
      : String(localized: "Next: \(date) · \(count) sessions", bundle: .target("VibeUI"))
  }

  private func lastText(_ stored: StoredArchiveRule) -> String {
    guard let last = stored.lastRun else {
      return String(localized: "Not run yet", bundle: .target("VibeUI"))
    }
    let date = last.date.formatted(
      .dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(.interface))
    return last.isTrial
      ? String(
        localized: "Last: \(date) · would have archived \(last.archived)",
        bundle: .target("VibeUI"))
      : String(
        localized: "Last: \(date) · \(last.archived) archived, \(last.skipped) skipped",
        bundle: .target("VibeUI"))
  }

  private var protectionList: SettingsFormSection {
    let rules = rules
    var rows = rules.protectionLines.map { line in
      SettingsRow(
        id: "protection-\(line.stored.id)",
        title: line.explanation.map { .verbatim($0) }
          ?? text(
            LocalizedStringResource(
              "This protection no longer reads with this version: no rule runs until it is removed.",
              bundle: .target("VibeUI"))),
        tone: line.explanation == nil ? .warning : .normal, control: .text,
        buttons: [
          SettingsButton(
            id: "remove",
            title: text(LocalizedStringResource("Remove", bundle: .target("VibeUI"))),
            perform: { [weak self] in
              self?.change { await rules.remove(protection: line.stored.id) }
            })
        ])
    }
    rows.append(
      SettingsRow(
        id: "new-protection", title: .verbatim(""), control: .text,
        buttons: [
          SettingsButton(
            id: "new",
            title: text(LocalizedStringResource("Add a Protection…", bundle: .target("VibeUI"))),
            isEnabled: rules.problem != .unreadable,
            perform: { [weak self] in self?.open(.protection) })
        ]))
    return SettingsFormSection(
      id: "protections",
      title: text(LocalizedStringResource("Protections", bundle: .target("VibeUI"))), rows: rows,
      footer: text(
        LocalizedStringResource(
          "A protected session is never archived by a rule, whatever the rule.",
          bundle: .target("VibeUI"))))
  }

  /// The notification after an archive (#508).
  private var notice: SettingsFormSection {
    let rules = rules
    return SettingsFormSection(
      id: "notice", title: nil,
      rows: [
        SettingsRow(
          id: "notifies",
          title: text(
            LocalizedStringResource("Notify me after each archive", bundle: .target("VibeUI"))),
          control: .toggle(
            isOn: rules.set.notifies,
            set: { notifies in Task { await rules.setNotifies(notifies) } }))
      ])
  }

  // MARK: - The sheet

  private func sections(of sheet: ArchiveRuleSheetModel) -> [SettingsFormSection] {
    if !sheet.renames.isEmpty { return [renaming(sheet)] }
    return [sentence(sheet)]
      + (sheet.current.map { [version($0, of: sheet), preview(sheet)] } ?? [])
      + [foot(sheet)]
  }

  private func sentence(_ sheet: ArchiveRuleSheetModel) -> SettingsFormSection {
    let title =
      switch sheet.purpose {
      case .newRules: LocalizedStringResource("New Rule", bundle: .target("VibeUI"))
      case .refine: LocalizedStringResource("Refine the Rule", bundle: .target("VibeUI"))
      case .protection: LocalizedStringResource("New Protection", bundle: .target("VibeUI"))
      }
    var rows = [
      SettingsRow(
        id: "sentence",
        title: sheet.purpose == .protection
          ? text(
            LocalizedStringResource(
              "Describe the sessions that must never be archived", bundle: .target("VibeUI")))
          : text(
            LocalizedStringResource(
              "Describe what should be archived, and when", bundle: .target("VibeUI"))),
        isEnabled: !sheet.isGenerating,
        control: .editor(
          text: sheet.sentence, get: { sheet.sentence }, set: { sheet.sentence = $0 }))
    ]
    if !sheet.options.isEmpty {
      rows.append(
        SettingsRow(
          id: "agent", title: text(LocalizedStringResource("Agent", bundle: .target("VibeUI"))),
          isEnabled: !sheet.isGenerating,
          control: .choice(
            selection: sheet.selectedAgent?.rawValue ?? "",
            options: sheet.options.map {
              SettingsOption(id: $0.id.rawValue, title: .verbatim($0.descriptor.displayName))
            }, set: { sheet.selectedAgent = AgentProviderID($0) })))
    } else if sheet.optionsLoaded {
      rows.append(
        SettingsRow(
          id: "no-agent",
          title: text(
            LocalizedStringResource(
              "No agent can translate a sentence now. Claude Code or Codex must be installed and signed in.",
              bundle: .target("VibeUI"))), tone: .warning, control: .text))
    }
    if let agent = sheet.generatingAgent {
      rows.append(
        SettingsRow(
          id: "generating",
          title: sheet.isRetrying
            ? text(
              LocalizedStringResource(
                "The first answer could not be used: it is asked once more.",
                bundle: .target("VibeUI")))
            : text(
              LocalizedStringResource("\(agent) is translating…", bundle: .target("VibeUI"))),
          control: .text,
          buttons: [
            SettingsButton(
              id: "stop",
              title: text(LocalizedStringResource("Cancel", bundle: .target("VibeUI"))),
              perform: { sheet.cancel() })
          ]))
    } else {
      rows.append(
        SettingsRow(
          id: "translate", title: .verbatim(""), control: .text,
          buttons: [
            SettingsButton(
              id: "translate",
              title: text(LocalizedStringResource("Translate", bundle: .target("VibeUI"))),
              isEnabled: !sheet.options.isEmpty
                && !sheet.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              perform: { sheet.translate() })
          ]))
    }
    if let problem = sheet.problem {
      rows.append(
        SettingsRow(
          id: "problem", title: .verbatim(sheet.message(of: problem)), tone: .warning,
          control: .text))
    }
    if let question = sheet.question {
      rows.append(
        SettingsRow(
          id: "question", title: .verbatim(question.text), isEnabled: !sheet.isGenerating,
          control: .text,
          buttons: question.choices.enumerated().map { index, choice in
            SettingsButton(
              id: "answer-\(index)", title: .verbatim(choice), perform: { sheet.answer(choice) })
          }))
    }
    return SettingsFormSection(id: "sheet", title: text(title), rows: rows)
  }

  private func version(
    _ version: ArchiveRuleSheetModel.Version, of sheet: ArchiveRuleSheetModel
  ) -> SettingsFormSection {
    let explanation = rules.explanation
    var rows = version.document.rules.enumerated().map { index, rule in
      SettingsRow(
        id: "made-\(index)",
        title: .verbatim(rule.name + " · " + explanation.shortSchedule(rule.schedule)),
        detail: .verbatim(explanation.sentence(of: rule)), control: .text)
    }
    rows += version.document.protections.enumerated().map { index, protection in
      SettingsRow(
        id: "kept-\(index)", title: .verbatim(explanation.sentence(of: protection)),
        control: .text)
    }
    if !version.assumptions.isEmpty {
      let chosen = version.assumptions.map { "« \($0.said) » → \($0.chosen)" }
        .formatted(.list(type: .and).locale(.interface))
      rows.append(
        SettingsRow(
          id: "assumptions",
          title: text(
            LocalizedStringResource("Chosen for you: \(chosen)", bundle: .target("VibeUI"))),
          control: .text))
    }
    rows.append(
      SettingsRow(
        id: "refine",
        title: text(
          LocalizedStringResource(
            "Refine: “rather on Friday at noon”, “except the site project”…",
            bundle: .target("VibeUI"))),
        isEnabled: !sheet.isGenerating,
        // Kept until the agent has answered: a refinement that fails is not typed again.
        control: .field(
          text: sheet.refinement, get: { sheet.refinement }, set: { sheet.refinement = $0 }),
        buttons: [
          SettingsButton(
            id: "refine", title: text(LocalizedStringResource("Refine", bundle: .target("VibeUI"))),
            isEnabled: !sheet.refinement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            perform: { sheet.refine() })
        ]))
    if sheet.versions.count > 1 {
      rows.append(
        SettingsRow(
          id: "versions",
          title: text(LocalizedStringResource("Versions", bundle: .target("VibeUI"))),
          control: .text,
          buttons: sheet.versions.enumerated().map { index, version in
            SettingsButton(
              id: "version-\(index)", title: .verbatim("\(index + 1)"),
              isEnabled: version != sheet.current && !sheet.isGenerating,
              perform: { sheet.goBack(to: version) })
          }))
    }
    return SettingsFormSection(
      id: "version",
      title: text(LocalizedStringResource("What these rules will do", bundle: .target("VibeUI"))),
      rows: rows)
  }

  private func preview(_ sheet: ArchiveRuleSheetModel) -> SettingsFormSection {
    let times = sheet.nextTimes.map {
      $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(.interface))
    }.joined(separator: " · ")
    let rows = sheet.preview
    let title: SettingsText =
      rows.isEmpty
      ? text(
        LocalizedStringResource(
          "No done session would be archived now.", bundle: .target("VibeUI")))
      // One text: a page of settings is not a list of hundreds of rows.
      : .verbatim(
        rows.map { $0.session.name + " — " + verdict($0) }.joined(separator: "\n"))
    return SettingsFormSection(
      id: "preview",
      title: text(LocalizedStringResource("On your sessions", bundle: .target("VibeUI"))),
      rows: [SettingsRow(id: "preview", title: title, control: .text)],
      footer: times.isEmpty
        ? nil : text(LocalizedStringResource("Next times: \(times)", bundle: .target("VibeUI"))))
  }

  private func verdict(_ row: ArchiveRuleSheetModel.PreviewRow) -> String {
    switch row.verdict {
    case .archive:
      let date =
        row.when?.formatted(
          .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute().locale(
            .interface)) ?? ""
      return String(localized: "\(date) · “\(row.ruleName ?? "")”", bundle: .target("VibeUI"))
    case .protected:
      return String(localized: "Never: protected", bundle: .target("VibeUI"))
    case .running:
      return String(localized: "Skipped while something runs in it", bundle: .target("VibeUI"))
    case .unarchived:
      return String(
        localized: "Skipped: you took it out of the archive", bundle: .target("VibeUI"))
    default:
      return ""
    }
  }

  private func foot(_ sheet: ArchiveRuleSheetModel) -> SettingsFormSection {
    let isProtection = sheet.purpose == .protection
    let canSave = sheet.current != nil && !sheet.isGenerating
    func save(trial: Bool) -> @MainActor () -> Void {
      { [weak self] in
        self?.change { if await sheet.save(trial: trial) { self?.closeSheet() } }
      }
    }
    var buttons = [
      SettingsButton(
        id: "save",
        title: isProtection
          ? text(LocalizedStringResource("Add", bundle: .target("VibeUI")))
          : text(LocalizedStringResource("Turn On", bundle: .target("VibeUI"))),
        isEnabled: canSave
          && !(isProtection && sheet.current?.document.protections.isEmpty == true),
        perform: save(trial: false))
    ]
    if !isProtection {
      buttons.append(
        SettingsButton(
          id: "try", title: text(LocalizedStringResource("Try First", bundle: .target("VibeUI"))),
          isEnabled: canSave, perform: save(trial: true)))
    }
    buttons.append(
      SettingsButton(
        id: "close", title: text(LocalizedStringResource("Cancel", bundle: .target("VibeUI"))),
        perform: { [weak self] in self?.closeSheet() }))
    return SettingsFormSection(
      id: "foot", title: nil,
      rows: [SettingsRow(id: "foot", title: .verbatim(""), control: .text, buttons: buttons)])
  }

  /// Another name for each rule whose name is taken.
  private func renaming(_ sheet: ArchiveRuleSheetModel) -> SettingsFormSection {
    var rows = sheet.renames.enumerated().map { index, rename in
      SettingsRow(
        id: "rename-\(rename.id)",
        title: text(
          LocalizedStringResource(
            "A rule is already named “\(rename.original)”. Give this one another name.",
            bundle: .target("VibeUI"))),
        control: .field(
          text: rename.name,
          get: { sheet.renames.indices.contains(index) ? sheet.renames[index].name : "" },
          set: { if sheet.renames.indices.contains(index) { sheet.renames[index].name = $0 } }))
    }
    if let problem = sheet.renameProblem, sheet.renames.contains(where: { !$0.name.isEmpty }) {
      rows.append(
        SettingsRow(id: "problem", title: .verbatim(problem), tone: .warning, control: .text))
    }
    rows.append(
      SettingsRow(
        id: "answers", title: .verbatim(""), control: .text,
        buttons: [
          SettingsButton(
            id: "save", title: text(LocalizedStringResource("Save", bundle: .target("VibeUI"))),
            isEnabled: sheet.renameProblem == nil,
            perform: { [weak self] in
              self?.change { if await sheet.saveRenamed() { self?.closeSheet() } }
            }),
          SettingsButton(
            id: "cancel", title: text(LocalizedStringResource("Cancel", bundle: .target("VibeUI"))),
            perform: { sheet.cancelRenames() }),
        ]))
    return SettingsFormSection(
      id: "rename",
      title: text(LocalizedStringResource("Rename the Rule", bundle: .target("VibeUI"))),
      rows: rows)
  }
}
