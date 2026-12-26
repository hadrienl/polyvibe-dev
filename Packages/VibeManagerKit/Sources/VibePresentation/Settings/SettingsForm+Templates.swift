import Foundation
import VibeDomain

extension SettingsForm {
  @MainActor
  static func templates(_ model: PromptTemplateLibraryModel) -> [SettingsFormSection] {
    func text(_ resource: LocalizedStringResource) -> SettingsText { .localized(resource) }
    let save = text(LocalizedStringResource("Save", bundle: .module))
    let discard = text(LocalizedStringResource("Don't Save", bundle: .module))
    let new = text(LocalizedStringResource("New Template", bundle: .module))
    let remove = text(LocalizedStringResource("Delete…", bundle: .module))
    let first: SettingsRow
    if model.all.isEmpty {
      first = SettingsRow(
        id: "new-template",
        title: text(LocalizedStringResource("No templates yet.", bundle: .module)),
        detail: text(
          LocalizedStringResource(
            "A template is a prompt with fields to fill in — “Review {{url}}” — ready to start a session from.",
            bundle: .module)),
        isEnabled: !model.isReadOnly, control: .text,
        buttons: [
          SettingsButton(id: "new", title: new, perform: { model.newTemplate() }),
          SettingsButton(
            id: "examples",
            title: text(LocalizedStringResource("Add Examples", bundle: .module)),
            perform: { Task { await model.addExamples() } }),
        ])
    } else {
      first = SettingsRow(
        id: "new-template", title: new, isEnabled: !model.isReadOnly, control: .text,
        buttons: [SettingsButton(id: "new", title: new, perform: { model.newTemplate() })])
    }
    var sections = [
      SettingsFormSection(
        id: "library", title: nil,
        rows: [
          first
        ]
          + model.all.map { template in
            SettingsRow(
              id: "template-\(template.id)", title: .verbatim(template.trimmedName), control: .text,
              buttons: [
                SettingsButton(
                  id: "select", title: .verbatim(template.trimmedName),
                  perform: { model.requestSelect(template.id) }),
                SettingsButton(
                  id: "duplicate",
                  title: text(LocalizedStringResource("Duplicate", bundle: .module)),
                  isEnabled: !model.isReadOnly,
                  perform: { Task { await model.duplicate(template.id) } }),
                SettingsButton(
                  id: "delete", title: remove, isEnabled: !model.isReadOnly,
                  confirmation: SettingsConfirmation(
                    title: remove,
                    message: text(
                      LocalizedStringResource(
                        "Sessions created from it keep their prompt.", bundle: .module)),
                    confirm: text(LocalizedStringResource("Delete", bundle: .module))),
                  perform: { Task { await model.delete(template.id) } }),
              ])
          })
    ]
    if model.pendingNavigation != nil {
      sections.append(
        SettingsFormSection(
          id: "unsaved", title: nil,
          rows: [
            SettingsRow(
              id: "unsaved",
              title: text(
                LocalizedStringResource(
                  "Your changes are lost if you don't save them.", bundle: .module)),
              control: .text,
              buttons: [
                SettingsButton(
                  id: "save", title: save, isEnabled: model.canSave,
                  perform: {
                    Task {
                      guard let navigation = model.pendingNavigation else { return }
                      await model.resolve(navigation, saving: true)
                    }
                  }),
                SettingsButton(
                  id: "discard", title: discard,
                  perform: {
                    Task {
                      guard let navigation = model.pendingNavigation else { return }
                      await model.resolve(navigation, saving: false)
                    }
                  }),
                SettingsButton(
                  id: "cancel", title: cancelTitle, perform: { model.dismissPendingNavigation() }),
              ])
          ]))
    }
    if let editing = model.editing {
      var rows = [
        SettingsRow(
          id: "name", title: text(LocalizedStringResource("Name", bundle: .module)),
          control: .field(
            text: editing.name, get: { model.editing?.name ?? "" },
            set: { model.editing?.name = $0 })),
        SettingsRow(
          id: "session-name", title: text(LocalizedStringResource("Session name", bundle: .module)),
          control: .field(
            text: editing.sessionNamePattern, get: { model.editing?.sessionNamePattern ?? "" },
            set: { model.editing?.sessionNamePattern = $0 })),
        SettingsRow(
          id: "folder", title: text(LocalizedStringResource("Folder", bundle: .module)),
          control: .field(
            text: editing.workingDirectoryPath ?? "",
            get: { model.editing?.workingDirectoryPath ?? "" },
            set: { model.editing?.workingDirectoryPath = $0.isEmpty ? nil : $0 })),
        SettingsRow(
          id: "body", title: text(LocalizedStringResource("Prompt", bundle: .module)),
          control: .editor(
            text: editing.body, get: { model.editing?.body ?? "" },
            set: { model.editing?.body = $0 })),
      ]
      rows += model.issues.map { issue in
        SettingsRow(
          id: "issue-\(issue.id)", title: .verbatim(issue.message),
          detail: .verbatim(issue.remedy), tone: .warning, control: .text)
      }
      rows.append(
        SettingsRow(
          id: "save", title: save, control: .text,
          buttons: [
            SettingsButton(
              id: "save", title: save, isEnabled: model.canSave,
              perform: { Task { await model.save() } }),
            SettingsButton(
              id: "revert", title: text(LocalizedStringResource("Revert", bundle: .module)),
              isEnabled: model.isEdited, perform: { model.revert() }),
          ]))
      sections.append(SettingsFormSection(id: "editing-\(editing.id)", title: nil, rows: rows))
      for field in editing.fields {
        let settings = editing.settings(for: field.name)
        sections.append(
          SettingsFormSection(
            id: "field-\(field.name)", title: .verbatim(field.name),
            rows: [
              SettingsRow(
                id: "label", title: text(LocalizedStringResource("Label", bundle: .module)),
                control: .field(
                  text: settings?.label ?? "",
                  get: { model.editing?.settings(for: field.name)?.label ?? "" },
                  set: { value in
                    model.updateSettings(for: field.name) { $0.label = value.isEmpty ? nil : value }
                  })),
              SettingsRow(
                id: "hint", title: text(LocalizedStringResource("Hint", bundle: .module)),
                control: .field(
                  text: settings?.help ?? "",
                  get: { model.editing?.settings(for: field.name)?.help ?? "" },
                  set: { value in
                    model.updateSettings(for: field.name) { $0.help = value.isEmpty ? nil : value }
                  })),
              SettingsRow(
                id: "required", title: text(LocalizedStringResource("Required", bundle: .module)),
                control: .toggle(
                  isOn: field.isRequired, set: { model.setRequired($0, for: field.name) })),
              SettingsRow(
                id: "multiline", title: text(LocalizedStringResource("Multiline", bundle: .module)),
                control: .toggle(
                  isOn: field.isMultiline,
                  set: { value in model.updateSettings(for: field.name) { $0.isMultiline = value } }
                )),
              SettingsRow(
                id: "sample", title: text(LocalizedStringResource("Try it", bundle: .module)),
                control: .field(
                  text: model.sampleValues[field.name] ?? "",
                  get: { model.sampleValues[field.name] ?? "" },
                  set: { model.sampleValues[field.name] = $0 })),
            ]))
      }
      if let preview = model.preview {
        sections.append(
          SettingsFormSection(
            id: "preview", title: text(LocalizedStringResource("Preview", bundle: .module)),
            rows: [
              SettingsRow(
                id: "preview", title: .verbatim(preview.sessionName ?? ""),
                control: .value(.verbatim(preview.prompt)))
            ]))
      }
    }
    if let failure = model.failure {
      sections.append(
        SettingsFormSection(
          id: "failure", title: nil,
          rows: [
            SettingsRow(id: "failure", title: .verbatim(failure), tone: .warning, control: .text)
          ]))
    }
    if case .unreadable(let reason) = model.state {
      sections.append(
        SettingsFormSection(
          id: "unreadable", title: nil,
          rows: [
            SettingsRow(id: "unreadable", title: .verbatim(reason), tone: .warning, control: .text)
          ]))
    }
    return sections
  }
}
