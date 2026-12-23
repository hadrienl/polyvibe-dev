import Foundation
import Testing
import VibeApplication

@testable import VibeDesktopComposition
@testable import VibePresentation

/// The avatars of Windows and Linux (#510), on the application composed for real: the library, its
/// page in the settings, and the avatar of the floating panel.
@MainActor
@Suite("The avatars outside the Mac")
struct DesktopAvatarsTests {
  /// The application on data of its own, thrown away with it.
  private final class Workspace {
    let data: URL
    let suite = "polyvibe-avatars-tests-\(UUID().uuidString)"
    let environment: DesktopEnvironment
    let library: DesktopAvatarLibrary

    @MainActor
    init() async throws {
      data = FileManager.default.temporaryDirectory
        .appendingPathComponent("VibeDesktopAvatars-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
      environment = DesktopEnvironment(
        configuration: DesktopEnvironment.Configuration(
          environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
          hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite))
      let composed = environment.appModel.desktopAvatars
      library = try #require(composed)
      await library.load()
    }

    deinit {
      try? FileManager.default.removeItem(at: data)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
  }

  private static func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<1_000 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  @Test("The default avatar is drawn, every expression of it")
  func defaultAvatar() async throws {
    let workspace = try await Workspace()
    #expect(workspace.library.inUse == .default)
    #expect(workspace.library.inUseImages.count == AvatarExpression.allCases.count)
    for image in workspace.library.inUseImages.values {
      var side = 0
      var isDrawn = false
      let drawing = image.drawing(points: 72) { made, rgba in
        side = made
        isDrawn = rgba.count == made * made * 4 && rgba.contains { $0 != 0 }
        return NSObject()
      }
      #expect(drawing != nil && side == 144 && isDrawn)
      // Made once for its size.
      #expect(image.drawing(points: 72) { _, _ in NSObject() } === drawing)
    }
  }

  @Test(
    "The page imports an archive, keeps it, renames it, exports it and deletes it",
    .timeLimit(.minutes(2)))
  func page() async throws {
    let workspace = try await Workspace()
    let library = workspace.library
    let page = AvatarPagePresentation(library: library)
    #expect(page.form.rows.map(\.id) == [.showAvatar(.default)])

    let archive = workspace.data.appendingPathComponent("archive.zip")
    await page.export(.default, includingDescription: true, to: archive)
    await page.importArchive(at: archive)
    #expect(page.form.rows.count == 2)
    let draft = try #require(library.selectedEntry)
    #expect(draft.isDraft)
    let shown = try #require(page.form.preview)
    #expect(shown.usesKeptDraft != nil)
    #expect(shown.tiles.count == 10 && !shown.tiles.contains { $0.image == nil })

    page.setUsesKeptDraft(true)
    page.perform(.keep(draft.id))
    #expect(await Self.eventually { library.inUse != .default })
    let kept = library.inUse

    page.perform(.rename(kept))
    #expect(page.form.renaming == kept)
    // Another avatar on screen: its name is not the one asked.
    library.choose(.avatar(.default))
    #expect(page.form.renaming == nil)
    library.choose(.avatar(kept))
    page.rename(to: "Haricot")
    #expect(await Self.eventually { page.form.preview?.name == "Haricot" })
    #expect(page.archiveName(kept).hasSuffix(".zip"))

    // Nothing is lost before the answer, nor by a refusal.
    page.perform(.delete(kept))
    #expect(page.form.question != nil)
    page.answer(false)
    #expect(page.form.question == nil && library.entry(kept) != nil)
    page.perform(.delete(kept))
    page.answer(true)
    #expect(await Self.eventually { library.entry(kept) == nil && library.inUse == .default })
  }

  @Test("A file that is no archive is refused, and said so")
  func refusedArchive() async throws {
    let workspace = try await Workspace()
    let page = AvatarPagePresentation(library: workspace.library)
    let file = workspace.data.appendingPathComponent("notes.zip")
    try Data("not an archive".utf8).write(to: file)
    await page.importArchive(at: file)
    #expect(page.form.rows.count == 1)
    #expect(page.form.preview?.notes.contains { $0.isWarning } == true)
  }

  @Test("The settings reach the page from the notifications, and choose the avatar in use")
  func settings() async throws {
    let workspace = try await Workspace()
    let model = workspace.environment.appModel
    let row = try #require(
      SettingsForm.sections(of: .requests, model: model).flatMap(\.rows).first { $0.id == "avatar" }
    )
    let button = try #require(row.buttons.first)
    button.perform()
    let groups = model.settingsGroups(hasPermissions: false, scope: .desktop)
    #expect(model.shownSettingsPage(in: groups, scope: .desktop) == .avatars)
    #expect(!groups.flatMap(\.pages).contains(.avatars))
    model.settingsPage = .alertSounds
    #expect(model.shownSettingsPage(in: groups, scope: .desktop) == .general)
  }

  @Test("The panel's avatar moves only while the panel is shown")
  func panelAvatar() async throws {
    let workspace = try await Workspace()
    let model = workspace.environment.appModel
    let panel = try #require(model.floatingPanel)
    let avatar = FloatingPanelAvatar(app: model, reducesMotion: false)
    let empty = FloatingPanelAvatar.State(model, panel: panel)
    avatar.update(empty, isShown: true)
    #expect(avatar.events(from: empty, to: empty).isEmpty)
    panel.toggleCollapsed()
    let folded = FloatingPanelAvatar.State(model, panel: panel)
    #expect(avatar.events(from: empty, to: folded) == [.bubbleClosed])
    // Folded, with the avatar kept on screen: nothing beside it.
    panel.idle = .avatarOnly
    let requests = RequestPalettePresentation(model: model)
    #expect(FloatingPanelForm(requests, panel: panel).elements.isEmpty)
    avatar.update(folded, isShown: false)
    let still = avatar.animator.expression
    try await Task.sleep(for: .milliseconds(300))
    #expect(avatar.animator.expression == still)
  }
}
