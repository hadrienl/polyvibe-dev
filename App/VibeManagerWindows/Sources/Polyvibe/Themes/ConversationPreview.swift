#if os(Windows) || os(Linux)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
  import VibePresentation

  #if os(Windows)
    import WinUI
    import WinUIBackend
  #else
    import CGtk
    import Gtk
    import GtkBackend
  #endif

  /// A few messages with the themes and the settings as they are, over them in Settings ›
  /// Conversation: what the Mac shows beside them (#896).
  struct ConversationPreview: SwiftCrossUI.View {
    @SwiftCrossUI.State private var themes: ModelMirror<DesktopConversationThemes>
    @SwiftCrossUI.State private var screen: ConversationPreviewScreen

    init(workspace: ConversationWorkspace) {
      _themes = SwiftCrossUI.State(
        wrappedValue: ModelMirror { DesktopConversationThemes(workspace: workspace, session: nil) })
      _screen = SwiftCrossUI.State(wrappedValue: ConversationPreviewScreen(workspace: workspace))
    }

    var body: some SwiftCrossUI.View {
      let _ = screen.themes = themes.value
      VStack(alignment: .leading, spacing: Look.small) {
        Text(Self.words("Preview")).font(.ui(.headline))
        ConversationPreviewSlot(screen: screen)
          // All of it: the page opens on its end, and would cut the first message.
          .frame(height: 304 * DesktopDisplay.shared.textScale)
          // Inside the card's own corners.
          .cornerRadius(Look.cardRadius - 1)
          .padding(1)
          .card()
      }
      .padding(.bottom, Look.small)
    }

    /// The Mac's own words for it.
    fileprivate static func words(_ key: String.LocalizationValue) -> String {
      String(localized: key, bundle: .target("VibeConversationUI"))
    }
  }

  /// The preview's messages, and the native view they are written in: the conversation's own.
  @MainActor
  final class ConversationPreviewScreen {
    /// The page's, read when it is drawn.
    var themes: DesktopConversationThemes?
    private let reader = ConversationReader()
    private let model: ConversationModel
    private let workspace: ConversationWorkspace
    private var appearance: ModelWatch<ConversationAppearance>?

    init(workspace: ConversationWorkspace) {
      self.workspace = workspace
      model = ConversationSample.preview(
        prompt: ConversationPreview.words("Run the tail's tests."),
        answer: ConversationPreview.words(
          "One test fails on a **replaced** file: I compare `inode` first."))
    }

    /// Made once the page is: with the toolkit running.
    private(set) lazy var native: NativeConversationView = {
      let native = NativeConversationView()
      appearance = ModelWatch({ [workspace] in workspace.appearance }) { [model] in
        model.appearance = $0
      }
      reader.view = native
      reader.show(model)
      return native
    }()
  }

  /// Looked at only: neither the pointer nor the keyboard goes in it, and the page scrolls over it.
  #if os(Windows)
    private struct ConversationPreviewSlot: WinUIElementRepresentable {
      let screen: ConversationPreviewScreen

      func makeWinUIElement(context _: Context) -> WinUI.Grid {
        let page = screen.native.page
        page.isHitTestVisible = false
        screen.native.scrollViewer.isTabStop = false
        screen.native.scrollViewer.isEnabled = false
        return page
      }

      func updateWinUIElement(_: WinUI.Grid, context: Context) {
        guard let themes = screen.themes else { return }
        screen.native.applyTheme(
          context.environment.colorScheme == .dark ? themes.dark : themes.light)
      }

      func sizeThatFits(
        _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
      ) -> ViewSize {
        ViewSize(proposal.width ?? 400, proposal.height ?? 304)
      }
    }
  #else
    private struct ConversationPreviewSlot: GtkWidgetRepresentable {
      let screen: ConversationPreviewScreen

      func makeGtkWidget(context _: Context) -> Gtk.Box {
        let box = Gtk.Box(orientation: .vertical)
        screen.native.showsWhole()
        box.add(screen.native.root)
        gtk_widget_set_can_target(box.widgetPointer, 0)
        gtk_widget_set_can_focus(box.widgetPointer, 0)
        return box
      }

      func updateGtkWidget(_: Gtk.Box, context: Context) {
        guard let themes = screen.themes else { return }
        screen.native.applyTheme(
          context.environment.colorScheme == .dark ? themes.dark : themes.light)
      }

      func sizeThatFits(
        _ proposal: ProposedViewSize, gtkWidget _: Gtk.Box, context _: Context
      ) -> ViewSize {
        ViewSize(proposal.width ?? 400, proposal.height ?? 304)
      }
    }
  #endif
#endif
