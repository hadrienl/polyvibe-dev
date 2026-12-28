#if os(Linux) || os(Windows)
  import SwiftCrossUI

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  /// The sidebar beside the session. SwiftCrossUI's split view neither folds its sidebar nor, on
  /// Windows, lets it be resized.
  struct ShellColumns<Sidebar: View, Detail: View>: View {
    let column: SidebarColumn
    let sidebar: Sidebar
    let detail: Detail
    @State private var frame: ModelMirror<SidebarFrame>

    init(
      _ column: SidebarColumn, @ViewBuilder sidebar: () -> Sidebar,
      @ViewBuilder detail: () -> Detail
    ) {
      self.column = column
      self.sidebar = sidebar()
      self.detail = detail()
      _frame = State(wrappedValue: column.frame)
    }

    var body: some View {
      let shown = frame.value
      HStack(spacing: 0) {
        // Folded, it is hidden and not taken away: its list is made once.
        HStack(spacing: 0) {
          Filling { [sidebar] in sidebar }.frame(width: shown.width - SidebarGrip.width)
          SidebarGrip(column: column).frame(width: SidebarGrip.width)
        }
        .surface(.sidebar)
        .frame(width: shown.isShown ? shown.width : 0, alignment: .leading)
        .inspect([.onCreate, .afterUpdate]) { NativeInput.setShown(shown.isShown, $0) }
        Filling { [detail] in detail }.frame(maxWidth: .infinity)
      }
      .inspect(.onCreate) { NativeHooks.prepareColumns($0) }
    }
  }
#endif
