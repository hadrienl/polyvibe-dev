#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeDesktopComposition
  import VibePresentation

  /// Over the session, what the Mac shows in a sheet or a popover about it (#494): the summary a
  /// restart sends, its icon, its theme. The conversation stays under it, where a theme is seen.
  struct SessionStageView: View {
    @State var sections: ModelMirror<[SettingsFormSection]>
    #if os(Linux)
      @State private var drawings = 0
    #endif

    init(sections: ModelMirror<[SettingsFormSection]>) {
      _sections = State(wrappedValue: sections)
    }

    var body: some View {
      if !sections.value.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(sections.value) { SettingsSectionView(section: $0) }
        }
        .padding(16)
        #if os(Linux)
          // GTK measures a menu too narrow before it has drawn it once: laid out again after.
          .onAppear { NativeHooks.afterIdle { drawings += 1 } }
        #endif
      }
    }
  }
#endif
