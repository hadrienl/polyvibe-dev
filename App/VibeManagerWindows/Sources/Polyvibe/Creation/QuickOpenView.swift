#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  /// Open Quickly on Windows and Linux (#497), over the main area. The keyboard stays in the
  /// field; what it finds is a native list, `QuickOpenList`, so that a letter typed lays out
  /// nothing here.
  struct QuickOpenView: View {
    let screen: CreationScreen

    var body: some View {
      let model = screen.model
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Text(QuickOpenForm.title).font(.ui(.headline))
          Spacer()
          Button("×", spoken: String(localized: "Close", bundle: .target("VibeUI"))) {
            model.closeQuickOpen()
          }
        }
        SwiftCrossUI.TextField(
          QuickOpenForm.placeholder,
          text: screen.text(
            of: .quickOpen, get: { model.quickOpen.text }, set: { model.typeQuickOpen($0) })
        )
        .inspect(.onCreate) { element in
          screen.register(element, as: .quickOpen)
          NativeAccessibility.setLabel(QuickOpenForm.title, of: element)
          NativeInput.observeKeys(of: element) { screen.quickOpenKey($0) }
          screen.focus(.quickOpen)
        }
        QuickOpenListView(screen: screen)
      }
      .padding(20)
      .frame(maxWidth: 680, maxHeight: .infinity)
    }
  }
#endif
