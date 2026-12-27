#if os(Linux) || os(Windows)
  import Foundation
  @_spi(Backends) import SwiftCrossUI
  import VibeDesktopComposition

  #if os(Windows)
    import WinUI
    import WinUIBackend
    import WindowsFoundation
  #else
    import CConversationText
    import CGtk
    import Gtk
    import GtkBackend
  #endif

  /// A field of several lines as high as its text, between two heights, and which scrolls past the
  /// second, as on the Mac (#892). GTK's own is as high as its text without a limit: a long one went
  /// over the buttons under it.
  ///
  /// The text is measured once what is typed is drawn, and the window laid out again only when the
  /// field needs another height: never at each key (#890).
  struct GrowingEditor: SwiftCrossUI.View {
    private let text: SwiftCrossUI.Binding<String>
    private let least: Double
    private let most: Double
    private let created: (@MainActor @Sendable (NativeInput.Element) -> Void)?
    private let updated: (@MainActor @Sendable (NativeInput.Element) -> Void)?
    private let growing: EditorRoom?
    @SwiftCrossUI.State private var growth = EditorGrowth()

    /// `least` and `most`: its heights at the usual text size, the same when it does not grow.
    /// `created` is handed the native field once, when it is made; `updated` then too, and each time
    /// it is drawn. `growing` is told what the field takes past `least`.
    init(
      text: SwiftCrossUI.Binding<String>, least: Double, most: Double, growing: EditorRoom? = nil,
      created: (@MainActor @Sendable (NativeInput.Element) -> Void)? = nil,
      updated: (@MainActor @Sendable (NativeInput.Element) -> Void)? = nil
    ) {
      self.text = text
      self.least = least
      self.most = most
      self.growing = growing
      self.created = created
      self.updated = updated
    }

    var body: some SwiftCrossUI.View {
      let (growth, created, updated) = (growth, created, updated)
      let scale = DesktopDisplay.shared.textScale
      let _ = growth.most = most * scale
      let _ = growth.told = { [growing, least] in growing?.show($0 - least * scale) }
      EditorSlot(text: text) { field in
        if growth.follow(field) { created?(field) }
        updated?(field)
      }
      .frame(height: min(max(growth.needed, least * scale), most * scale).rounded(.up))
    }
  }

  /// What a field that grows takes past its least height, for a view that shares the room with it.
  @MainActor
  final class EditorRoom: SwiftCrossUI.ObservableObject {
    nonisolated(unsafe) let didChange = SwiftCrossUI.Publisher()
    private(set) var extra = 0.0 { didSet { didChange.send() } }

    func show(_ extra: Double) {
      let extra = max(0, extra)
      if extra != self.extra { self.extra = extra }
    }
  }

  /// The height a field's text needs, up to the most it is given.
  @MainActor
  final class EditorGrowth: SwiftCrossUI.ObservableObject {
    nonisolated(unsafe) let didChange = SwiftCrossUI.Publisher()
    private(set) var needed = 0.0 { didSet { didChange.send() } }
    var most = 0.0
    var told: (@MainActor (Double) -> Void)?
    private weak var field: NativeInput.Element?
    #if os(Windows)
      private var isMeasuring = false
      /// WinUI does not say how high a box's text is: a text of the same font is measured instead.
      private lazy var ruler = WinUI.TextBlock()
    #endif

    /// Whether the field is a new one.
    func follow(_ field: NativeInput.Element) -> Bool {
      guard self.field !== field else { return false }
      self.field = field
      #if os(Windows)
        guard let box = field as? WinUI.TextBox else { return true }
        WinUI.ScrollViewer.setVerticalScrollBarVisibility(box, .auto)
        box.textChanged.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated { self?.measureSoon() }
        }
        box.sizeChanged.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated { self?.measureSoon() }
        }
      #else
        polyvibe_editor_follow(
          field.widgetPointer,
          { context, height in
            guard let context else { return }
            let growth = Unmanaged<EditorGrowth>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { growth.hear(Double(height)) }
          }, Unmanaged.passRetained(self).toOpaque(),
          { context in
            if let context { Unmanaged<EditorGrowth>.fromOpaque(context).release() }
          })
      #endif
      return true
    }

    /// Published only when the field changes height: past the most, it scrolls.
    private func hear(_ height: Double) {
      let height = min(height, most)
      guard abs(height - needed) >= 1 else { return }
      needed = height
      told?(height)
    }

    #if os(Windows)
      /// Once for the keys typed meanwhile, after they are drawn.
      private func measureSoon() {
        guard !isMeasuring else { return }
        isMeasuring = true
        NativeHooks.afterIdle { [weak self] in
          self?.isMeasuring = false
          self?.measure()
        }
      }

      private func measure() {
        guard let box = field as? WinUI.TextBox, box.actualWidth > 0 else { return }
        let text = box.text
        // Past any limit in any width: not worth measuring at each key.
        guard text.utf16.count < 6_000 else { return hear(most) }
        let (padding, border) = (box.padding, box.borderThickness)
        ruler.fontFamily = box.fontFamily
        ruler.fontSize = box.fontSize
        ruler.fontWeight = box.fontWeight
        ruler.textWrapping = .wrap
        // The box ends its lines with a return; a last line, empty, is one all the same.
        ruler.text = text.replacingOccurrences(of: "\r", with: "\n") + "\u{200B}"
        let width =
          box.actualWidth - padding.left - padding.right - border.left - border.right
        try? ruler.measure(Size(width: Float(max(1, width)), height: .infinity))
        hear(
          Double(ruler.desiredSize.height) + padding.top + padding.bottom + border.top
            + border.bottom + 1)
      }
    #endif
  }

  #if os(Windows)
    /// SwiftCrossUI's field: WinUI scrolls it itself.
    private struct EditorSlot: SwiftCrossUI.View {
      let text: SwiftCrossUI.Binding<String>
      let drawn: @MainActor @Sendable (NativeInput.Element) -> Void

      var body: some SwiftCrossUI.View {
        SwiftCrossUI.TextEditor(text: text).inspect([.onCreate, .afterUpdate], drawn)
      }
    }
  #else
    /// SwiftCrossUI's field in a scrolled window, which it is made to be in: alone, GTK gives it the
    /// height of its text whatever is asked for.
    private struct EditorSlot: SwiftCrossUI.View {
      let text: SwiftCrossUI.Binding<String>
      let drawn: @MainActor @Sendable (NativeInput.Element) -> Void

      var body: some SwiftCrossUI.View { SwiftCrossUI.TextEditor(text: text) }

      func asWidget<Backend: BaseAppBackend>(
        _ children: any ViewGraphNodeChildren, backend: Backend
      ) -> Backend.Widget {
        let slot = backend.createScrollContainer(for: children.widgets[0].into())
        if let slot = slot as? Gtk.Widget { polyvibe_editor_slot(slot.widgetPointer) }
        drawn(children.widgets[0].into())
        return slot
      }

      func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren,
        proposedSize: ProposedViewSize, environment: EnvironmentValues, backend: Backend
      ) -> ViewLayoutResult {
        layoutableChildren(backend: backend, children: children)[0]
          .computeLayout(proposedSize: proposedSize, environment: environment)
      }

      func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
      ) {
        _ = layoutableChildren(backend: backend, children: children)[0].commit()
        backend.setSize(
          of: widget,
          to: SIMD2(
            LayoutSystem.roundSize(layout.size.width), LayoutSystem.roundSize(layout.size.height)))
        drawn(children.widgets[0].into())
      }
    }
  #endif

  extension NativeInput {
    /// For the interface proof: whether the caret is in the part of the field on screen.
    static func showsCaret(in field: Element) -> Bool {
      #if os(Windows)
        guard let box = field as? WinUI.TextBox else { return false }
        // WinUI gives no character of an empty text a place.
        guard !box.text.isEmpty else { return box.actualHeight > 0 }
        guard
          let first = try? box.getRectFromCharacterIndex(0, false),
          let caret = try? box.getRectFromCharacterIndex(
            max(0, box.selectionStart - 1), box.selectionStart > 0),
          let scroll = scrollViewer(in: box)
        else { return false }
        // From the first line: WinUI's places are those in the whole text, not in what is on screen.
        let top = Double(caret.y - first.y)
        return top >= scroll.verticalOffset - 1
          && top + Double(caret.height) <= scroll.verticalOffset + scroll.viewportHeight + 1
      #else
        polyvibe_editor_shows_caret(field.widgetPointer) != 0
      #endif
    }

    #if os(Windows)
      private static func scrollViewer(in element: WinUI.DependencyObject) -> WinUI.ScrollViewer? {
        for index in 0..<VisualTreeHelper.getChildrenCount(element) {
          guard let child = VisualTreeHelper.getChild(element, index) else { continue }
          if let found = child as? WinUI.ScrollViewer ?? scrollViewer(in: child) { return found }
        }
        return nil
      }
    #endif
  }
#endif
