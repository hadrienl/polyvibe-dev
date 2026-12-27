#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  /// Open Quickly on Windows and Linux (#497), a panel over the main area, as on the Mac. The
  /// keyboard stays in the field; the panel and what it finds are native, `QuickOpenList`, so that a
  /// letter typed lays out nothing here, not even when the panel grows.
  struct QuickOpenView: View {
    let screen: CreationScreen

    static let width = 640.0
    /// From the top of the main area to the panel.
    static let top = 56
    /// The field's place at the head of the panel, which leaves it empty.
    static let fieldHeight = 52
    private static let margin = 10
    /// On each side of the panel, for its shadow: GTK cuts it at the edge of the widget.
    #if os(Linux)
      static let shade = 30
    #else
      static let shade = 0
    #endif

    var body: some View {
      let model = screen.model
      ZStack(alignment: .top) {
        // A click outside the panel closes it, and goes nowhere else.
        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
          .onTapGesture { NativeHooks.afterIdle { model.closeQuickOpen() } }
        QuickOpenListView(screen: screen)
          .frame(maxWidth: Self.width + Double(2 * Self.shade), maxHeight: .infinity)
        field
          .padding(.horizontal, Self.margin + Self.shade)
          .padding(.top, Self.top + Self.margin)
          .frame(maxWidth: Self.width + Double(2 * Self.shade))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var field: some View {
      let (screen, model) = (screen, screen.model)
      return SwiftCrossUI.TextField(
        QuickOpenForm.placeholder,
        text: screen.text(
          of: .quickOpen, get: { model.quickOpen.text }, set: { model.typeQuickOpen($0) })
      )
      .inspect(.onCreate) { element in
        #if os(Linux)
          NativeLook.addSearchIcon(to: element)
        #endif
        screen.register(element, as: .quickOpen)
        NativeAccessibility.setLabel(QuickOpenForm.title, of: element)
        NativeInput.observeKeys(of: element) { screen.quickOpenKey($0) }
        screen.focus(.quickOpen)
      }
    }
  }
#endif
