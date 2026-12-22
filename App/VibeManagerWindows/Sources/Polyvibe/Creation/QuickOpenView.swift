#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  /// Open Quickly on Windows and Linux (#497), over the main area. The keyboard stays in the
  /// field; the rows are ten at most, the selection among them (`QuickOpenForm`).
  struct QuickOpenView: View {
    let screen: CreationScreen
    let form: QuickOpenForm

    var body: some View {
      let model = screen.model
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Text(QuickOpenForm.title).font(.headline)
          Spacer()
          if let position = form.position {
            Text(position).font(.caption).foregroundColor(.gray)
          }
          Button("×") { model.closeQuickOpen() }
        }
        TextField(
          QuickOpenForm.placeholder,
          text: Binding(get: { model.quickOpen.text }, set: { model.typeQuickOpen($0) })
        )
        .inspect(.onCreate) { element in
          screen.register(element, as: .quickOpen)
          NativeAccessibility.setLabel(QuickOpenForm.title, of: element)
          NativeInput.observeKeys(of: element) { screen.quickOpenKey($0) }
          screen.focus(.quickOpen)
        }
        if let header = form.header {
          Text(header).font(.caption).foregroundColor(.gray)
        }
        ForEach(form.rows) { row in
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
              Button((row.isSelected ? "› " : "") + row.name) { model.openQuickOpen(row.sessionID) }
              Spacer()
              Text(row.state).font(.caption).foregroundColor(.gray)
            }
            if let reason = row.reason {
              Text(reason).font(.caption).foregroundColor(.gray)
            }
          }
          .padding(4)
          .background(row.isSelected ? Color.blue.opacity(0.22) : Color.clear)
        }
        if let notice = form.notice { Text(notice) }
        if let indexing = form.indexing {
          Text(indexing).font(.caption).foregroundColor(.gray)
        }
        if let help = form.help { Text(help).font(.caption).foregroundColor(.gray) }
        Spacer()
      }
      .padding(20)
      .frame(maxWidth: 680, maxHeight: .infinity)
    }
  }
#endif
