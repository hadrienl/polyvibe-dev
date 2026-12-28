#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation

  /// Settings › Notifications › Avatars on Windows and Linux (#510): the avatars and what makes one
  /// on the left, the one selected on the right, as on the Mac (#154).
  struct AvatarsPage: SwiftCrossUI.View {
    typealias Form = AvatarPageForm<DesktopAvatarImage>

    static let rowPoints = 44
    static let facePoints = 120
    static let tilePoints = 56
    static let tileWidth = 72.0
    /// The two sides: together, what the settings window has room for at its first size.
    static let listWidth = 220.0
    static let previewWidth = 392.0

    private let screen: AvatarsScreen
    @SwiftCrossUI.State private var form: ModelMirror<Form>
    @Environment(\.chooseFile) private var chooseFile

    init(screen: AvatarsScreen) {
      self.screen = screen
      _form = SwiftCrossUI.State(wrappedValue: screen.form)
    }

    /// Scrolled sideways when the window is narrower, so that the page asks for no width at all: on
    /// GTK, content wider than the window makes SwiftCrossUI and GTK resize it in turn without end,
    /// down to its title bar.
    var body: some SwiftCrossUI.View {
      ScrollView(.horizontal) {
        #if os(Linux)
          content.inspect(.onCreate) { NativeHooks.scrollsPageVertically(from: $0) }
        #else
          content
        #endif
      }
      .onAppear { screen.appear() }
      .onDisappear { screen.disappear() }
      .onChange(of: form.value.question?.id) { ask() }
    }

    private var content: some SwiftCrossUI.View {
      HStack(alignment: .top, spacing: 24) {
        VStack(alignment: .leading, spacing: 12) {
          Text(form.value.summary).font(.ui(.caption)).foregroundColor(.secondaryText)
          VStack(alignment: .leading, spacing: 2) {
            ForEach(form.value.rows) { row in AvatarRowView(row: row, perform: perform) }
          }
          if form.value.isImporting { Text(AvatarPageWording.readingArchive) }
          AvatarCreationView(
            screen: screen, creation: form.value.creation,
            revision: form.value.descriptionRevision, perform: perform)
        }
        .frame(width: Self.listWidth, alignment: .leading)
        if let preview = form.value.preview {
          AvatarPreviewView(
            screen: screen, preview: preview, renaming: form.value.renaming, perform: perform)
        }
      }
    }

    /// Asked over the window as the settings ask; only the answer that confirms does anything.
    private func ask() {
      guard let question = form.value.question else { return }
      SettingsQuestion.press(
        SettingsButton(
          id: "avatar-question", title: .verbatim(question.confirm),
          confirmation: SettingsConfirmation(
            title: .verbatim(question.title), message: .verbatim(question.message),
            confirm: .verbatim(question.confirm)),
          perform: { [page = screen.page] in page.answer(true) }))
    }

    private func perform(_ command: AvatarPageCommand) {
      switch command {
      case .importArchive:
        Task {
          guard let url = await chooseFile(title: AvatarPageWording.importArchive) else { return }
          await screen.page.importArchive(at: url)
        }
      case .export(let id, let includingDescription):
        screen.export(id, includingDescription: includingDescription)
      default: screen.page.perform(command)
      }
    }
  }

  private struct AvatarRowView: SwiftCrossUI.View {
    let row: AvatarsPage.Form.Row
    let perform: @MainActor (AvatarPageCommand) -> Void

    var body: some SwiftCrossUI.View {
      let row = row
      let detail = ([row.detail] + row.badges).joined(separator: " · ")
      FiniteWidth {
        SwiftCrossUI.Button(action: { perform(row.id) }) {
          HStack(spacing: 10) {
            AvatarPicture(image: row.image, points: AvatarsPage.rowPoints)
            VStack(alignment: .leading, spacing: 2) {
              Text(row.name).lineLimit(1)
              Text(detail).font(.ui(.caption)).foregroundColor(.secondaryText)
            }
            Spacer()
          }
          .frame(maxWidth: .infinity)
        }
        .inspect([.onCreate, .afterUpdate]) { button in
          NativeLook.apply(.subtle, to: button)
          NativeAccessibility.setLabel(
            SpokenState.selected([row.name, detail].joined(separator: ", "), row.isSelected),
            of: button)
        }
        .background(row.isSelected ? Color.chosenRow : Color.clear)
        .cornerRadius(Look.chosenRowRadius)
      }
    }
  }

  /// The card that makes an avatar: described to an agent, or read from an archive.
  private struct AvatarCreationView: SwiftCrossUI.View {
    private struct Agent: Equatable, CustomStringConvertible {
      let agent: AvatarsPage.Form.Agent
      var description: String { agent.title }
    }

    let screen: AvatarsScreen
    let creation: AvatarsPage.Form.Creation
    let revision: Int
    let perform: @MainActor (AvatarPageCommand) -> Void
    @SwiftCrossUI.State private var text = ""

    var body: some SwiftCrossUI.View {
      VStack(alignment: .leading, spacing: 8) {
        SymbolButton(
          // Without a sign: beside one, its words take two lines in this narrow card.
          AvatarPageWording.create,
          spoken: SpokenState.expanded(AvatarPageWording.create, creation.isOpen)
        ) { perform(.toggleCreation) }
        .disabled(!creation.isEnabled)
        Text(creation.detail).font(.ui(.caption)).foregroundColor(.secondaryText)
        if creation.isOpen {
          Text(AvatarPageWording.description)
          TextEditor(text: $text, least: 90, most: 180)
            .spoken(AvatarPageWording.description)
          Text(AvatarPageWording.descriptionHelp).font(.ui(.caption)).foregroundColor(
            .secondaryText)
          if !creation.agents.isEmpty {
            Text(AvatarPageWording.drawnBy)
            Picker(of: creation.agents.filter(\.isEnabled).map(Agent.init), selection: agent)
              .pickerStyle(.menu)
              .spoken(AvatarPageWording.drawnBy)
            // Not in the menu, which cannot show a choice as disabled: said with why.
            ForEach(creation.agents.filter { !$0.isEnabled }) { agent in
              Text(agent.title).font(.ui(.caption)).foregroundColor(.secondaryText)
            }
            Text(AvatarPageWording.quota).font(.ui(.caption)).foregroundColor(.secondaryText)
          }
          SymbolButton(AvatarPageWording.generate, look: .accent) { perform(.generate) }
            .disabled(!creation.canGenerate)
        }
        SymbolButton(AvatarPageWording.importArchive, look: .subtle) { perform(.importArchive) }
          .disabled(!creation.isEnabled)
          .padding(.leading, -Look.buttonInset)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .card()
      .onChange(of: text) { screen.page.describe(text) }
      .onChange(of: revision, initial: true) { text = screen.page.library.description }
    }

    private var agent: SwiftCrossUI.Binding<Agent?> {
      SwiftCrossUI.Binding(
        get: { creation.agents.first { $0.id == creation.selectedAgent }.map(Agent.init) },
        set: { choice in
          if let agent = choice?.agent, agent.isEnabled { screen.page.selectAgent(agent.id) }
        })
    }
  }

  /// The avatar selected, in its role, what can be done to it, and its expressions.
  private struct AvatarPreviewView: SwiftCrossUI.View {
    let screen: AvatarsScreen
    let preview: AvatarsPage.Form.Preview
    let renaming: AvatarID?
    let perform: @MainActor (AvatarPageCommand) -> Void

    var body: some SwiftCrossUI.View {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .top, spacing: 12) {
          if preview.isAnimated { AvatarFaceView(face: screen.face) }
          VStack(alignment: .leading, spacing: 4) {
            Text(preview.name).font(.ui(.headline))
            Text(([preview.detail] + preview.badges).joined(separator: " · "))
              .font(.ui(.caption)).foregroundColor(.secondaryText)
            if let description = preview.description { Text(description) }
          }
          .frame(width: Self.titleWidth, alignment: .leading)
        }
        // Each text has its width, on which it wraps: sideways, the page has no end. The buttons
        // have their own whole, scrolled to where a language makes them longer. Each one is fixed,
        // not their line: SwiftCrossUI shares out a line again when it draws it, and cuts them.
        ForEach(Array(preview.notes.enumerated()), id: \.offset) { _, note in
          Text(note.text).foregroundColor(note.isWarning ? .warningText : .secondaryText)
            .frame(width: AvatarsPage.previewWidth, alignment: .leading)
        }
        if let progress = preview.progress {
          Text(progress).frame(width: AvatarsPage.previewWidth, alignment: .leading)
        }
        if let renaming {
          AvatarRenameView(page: screen.page, id: renaming)
            .frame(width: AvatarsPage.previewWidth, alignment: .leading)
        }
        ForEach(Array(preview.buttons.enumerated()), id: \.offset) { _, line in
          HStack(spacing: 8) {
            ForEach(line) { button in
              SymbolButton(button.title, look: isMain(button) ? .accent : .standard) {
                perform(button.id)
              }
              .disabled(!button.isEnabled)
              .fixedSize()
            }
          }
        }
        if let uses = preview.usesKeptDraft {
          // The box before its words: SwiftCrossUI's puts them the other way round.
          HStack(spacing: 8) {
            Toggle(
              "", spoken: AvatarPageWording.useKept,
              isOn: SwiftCrossUI.Binding(
                get: { uses }, set: { screen.page.setUsesKeptDraft($0) })
            )
            .toggleStyle(.checkbox)
            Text(AvatarPageWording.useKept)
          }
          .frame(width: AvatarsPage.previewWidth, alignment: .leading)
        }
        if !preview.tiles.isEmpty { expressions }
      }
    }

    /// What the avatar shown is there for: used, or kept.
    private func isMain(_ button: AvatarsPage.Form.Button) -> Bool {
      guard button.id == preview.buttons.first?.first?.id else { return false }
      switch button.id {
      case .use, .keep, .complete, .saveAgain, .retry: return true
      default: return false
      }
    }

    private static let columns = 5
    /// Beside the picture.
    private static let titleWidth = AvatarsPage.previewWidth - Double(AvatarsPage.facePoints) - 12

    private var expressions: some SwiftCrossUI.View {
      VStack(alignment: .leading, spacing: 8) {
        Text(AvatarPageWording.expressions).font(.ui(.headline))
        if let detail = preview.expressionsDetail {
          Text(detail).font(.ui(.caption)).foregroundColor(.secondaryText)
            .frame(width: AvatarsPage.previewWidth, alignment: .leading)
        }
        ForEach(
          Array(stride(from: 0, to: preview.tiles.count, by: Self.columns)), id: \.self
        ) { start in
          HStack(alignment: .top, spacing: 8) {
            ForEach(Array(preview.tiles[start...].prefix(Self.columns))) { tile in
              AvatarTileView(tile: tile, perform: perform)
            }
          }
        }
      }
    }
  }

  /// The preview's picture, on its own: it changes several times a second, and the page does not.
  private struct AvatarFaceView: SwiftCrossUI.View {
    @SwiftCrossUI.State private var face: ModelMirror<AvatarsScreen.Face>

    init(face: ModelMirror<AvatarsScreen.Face>) {
      _face = SwiftCrossUI.State(wrappedValue: face)
    }

    var body: some SwiftCrossUI.View {
      AvatarPicture(
        image: face.value.image, points: AvatarsPage.facePoints,
        label: AvatarPageWording.animatedPreview)
    }
  }

  private struct AvatarTileView: SwiftCrossUI.View {
    let tile: AvatarsPage.Form.Tile
    let perform: @MainActor (AvatarPageCommand) -> Void

    var body: some SwiftCrossUI.View {
      VStack(spacing: 2) {
        AvatarPicture(image: tile.image, points: AvatarsPage.tilePoints, label: tile.name)
        // On two lines or one, what is under the names is on one line.
        Text(tile.name).centred().font(.ui(.caption)).foregroundColor(
          tile.isMissing ? .warningText : .secondaryText
        )
        .frame(minHeight: 32, alignment: .top)
        if let button = tile.button {
          let help = button.help ?? button.title
          IconButton(
            name: help, symbol: tile.image == nil ? .add : .refresh, side: Look.rowButton
          ) { perform(button.id) }
          .disabled(!button.isEnabled)
        }
      }
      .frame(width: AvatarsPage.tileWidth)
    }
  }

  private struct AvatarRenameView: SwiftCrossUI.View {
    let page: AvatarPagePresentation<DesktopAvatarImage>
    let id: AvatarID
    @SwiftCrossUI.State private var name = ""

    var body: some SwiftCrossUI.View {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          TextField(AvatarPageWording.name, text: $name).spoken(AvatarPageWording.name)
          Button(AvatarPageWording.rename) { page.rename(to: name) }
            .disabled(name.isEmpty)
            .fixedSize()
          Button(AvatarPageWording.cancel) { page.rename(to: nil) }.fixedSize()
        }
        Text(AvatarPageWording.nameLimit).font(.ui(.caption)).foregroundColor(.secondaryText)
      }
      .onChange(of: id, initial: true) {
        name = page.library.entry(id).map(AvatarPresentation.name(of:)) ?? ""
      }
    }
  }
#endif
