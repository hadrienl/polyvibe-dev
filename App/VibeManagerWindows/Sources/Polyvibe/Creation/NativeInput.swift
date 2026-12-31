#if os(Linux) || os(Windows)
  import Foundation

  #if os(Windows)
    import UWP
    import WinSDK
    import WinUI
  #else
    import CConversationText
    import CGtk
    import Gtk
  #endif

  /// A key a field gives to the application before taking it itself (#497).
  struct FieldKey: Equatable {
    enum Name: Equatable {
      case enter, escape, up, down, pageUp, pageDown, tab
    }
    var name: Name
    var shift = false
    var alt = false
    var control = false
    /// Held down: pressed in the menu or the field that had the keyboard before, maybe. It sends
    /// nothing. Known on Windows only.
    var isRepeat = false

    static let enter = FieldKey(name: .enter)
    var isPlain: Bool { !shift && !alt && !control }
  }

  /// What SwiftCrossUI has no API for in a field: its keys, the files dropped on it, the caret put
  /// in it, and a view kept in the window without being shown.
  @MainActor
  enum NativeInput {
    #if os(Linux)
      typealias Element = Gtk.Widget

      private final class Handler<Closure> {
        let call: Closure
        init(_ call: Closure) { self.call = call }
      }

      /// `afterContent`: only the keys nothing inside `element` took.
      static func observeKeys(
        of element: Element, afterContent: Bool = false,
        _ handler: @escaping @MainActor (FieldKey) -> Bool
      ) {
        typealias Box = Handler<@MainActor (FieldKey) -> Bool>
        polyvibe_keys_connect(
          UnsafeMutableRawPointer(element.widgetPointer), afterContent ? 1 : 0,
          { context, symbol, modifiers in
            guard let context else { return 0 }
            let name: FieldKey.Name
            switch Int32(bitPattern: symbol) {
            case GDK_KEY_Return, GDK_KEY_KP_Enter, GDK_KEY_ISO_Enter: name = .enter
            case GDK_KEY_Escape: name = .escape
            case GDK_KEY_Up, GDK_KEY_KP_Up: name = .up
            case GDK_KEY_Down, GDK_KEY_KP_Down: name = .down
            case GDK_KEY_Page_Up, GDK_KEY_KP_Page_Up: name = .pageUp
            case GDK_KEY_Page_Down, GDK_KEY_KP_Page_Down: name = .pageDown
            case GDK_KEY_Tab, GDK_KEY_ISO_Left_Tab: name = .tab
            default: return 0
            }
            let key = FieldKey(
              name: name, shift: modifiers & GDK_SHIFT_MASK.rawValue != 0,
              alt: modifiers & GDK_ALT_MASK.rawValue != 0,
              control: modifiers & GDK_CONTROL_MASK.rawValue != 0)
            let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated { box.call(key) } ? 1 : 0
          },
          Unmanaged.passRetained(Box(handler)).toOpaque(),
          { context in
            if let context { Unmanaged<Box>.fromOpaque(context).release() }
          })
      }

      /// The files dropped on `element`, and whether they fell in `zone`, a part of it. One target
      /// for both: of two nested ones, the outer takes every drop.
      static func observeFiles(
        of element: Element, zone: @escaping @MainActor () -> Element?,
        _ handler: @escaping @MainActor ([URL], Bool) -> Bool
      ) {
        typealias Box = Handler<@MainActor ([URL], Double, Double) -> Bool>
        let outer = element.widgetPointer
        let drop: @MainActor ([URL], Double, Double) -> Bool = { files, x, y in
          var bounds = graphene_rect_t()
          var point = graphene_point_t(x: Float(x), y: Float(y))
          let isInZone =
            zone().map {
              gtk_widget_compute_bounds($0.widgetPointer, outer, &bounds) != 0
                && graphene_rect_contains_point(&bounds, &point)
            } ?? false
          return handler(files, isInZone)
        }
        polyvibe_files_connect(
          UnsafeMutableRawPointer(element.widgetPointer),
          { context, paths, count, x, y in
            guard let context, let paths else { return 0 }
            let files = (0..<Int(count)).compactMap { index in
              paths[index].map { URL(fileURLWithPath: String(cString: $0)) }
            }
            let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated { box.call(files, x, y) } ? 1 : 0
          },
          Unmanaged.passRetained(Box(drop)).toOpaque(),
          { context in
            if let context { Unmanaged<Box>.fromOpaque(context).release() }
          })
      }

      static func focus(_ element: Element) {
        gtk_widget_grab_focus(element.widgetPointer)
      }

      /// The keyboard goes to the first control in `element`.
      @discardableResult
      static func focusFirst(in element: Element) -> Bool {
        gtk_widget_get_mapped(element.widgetPointer) != 0
          && gtk_widget_child_focus(element.widgetPointer, GTK_DIR_TAB_FORWARD) != 0
      }

      /// GTK tells each change as it is made: what a field holds is what the model was told.
      static func text(of _: Element) -> String? { nil }

      /// The text of a field of several lines.
      static func editorText(of element: Element) -> String? {
        (element as? Gtk.TextView)?.buffer.text
      }

      /// GTK tells a text replaced as an empty one, then the new one: neither is typed.
      static func setEditorText(_ text: String, of element: Element) {
        guard let buffer = (element as? Gtk.TextView)?.buffer else { return }
        buffer.withBlockedSignal(named: "changed") { buffer.text = text }
      }

      /// GTK leaves it there itself.
      static func moveCaretToEnd(of _: Element) {}

      static func hasFocus(_ element: Element) -> Bool {
        gtk_widget_get_state_flags(element.widgetPointer).rawValue
          & GTK_STATE_FLAG_FOCUS_WITHIN.rawValue != 0
      }

      static func setShown(_ isShown: Bool, _ element: Element) {
        gtk_widget_set_visible(element.widgetPointer, isShown ? 1 : 0)
      }
    #else
      typealias Element = WinUI.FrameworkElement

      /// `afterContent`: only the keys nothing inside `element` took.
      static func observeKeys(
        of element: Element, afterContent: Bool = false,
        _ handler: @escaping @MainActor (FieldKey) -> Bool
      ) {
        // A key an input method is composing with is the input method's: Enter accepts its text.
        var composing = false
        if let box = element as? WinUI.TextBox {
          box.textCompositionStarted.addHandler { _, _ in composing = true }
          box.textCompositionEnded.addHandler { _, _ in composing = false }
        }
        let pressed: (WinUI.KeyRoutedEventArgs?) -> Void = { args in
          MainActor.assumeIsolated {
            guard let args, !composing else { return }
            let name: FieldKey.Name
            switch args.key {
            case .enter: name = .enter
            case .escape: name = .escape
            case .up: name = .up
            case .down: name = .down
            case .pageUp: name = .pageUp
            case .pageDown: name = .pageDown
            case .tab: name = .tab
            default: return
            }
            let key = FieldKey(
              name: name, shift: GetKeyState(VK_SHIFT) < 0, alt: GetKeyState(VK_MENU) < 0,
              control: GetKeyState(VK_CONTROL) < 0, isRepeat: args.keyStatus.wasKeyDown)
            if handler(key) { args.handled = true }
          }
        }
        if afterContent {
          element.keyDown.addHandler { _, args in pressed(args) }
        } else {
          element.previewKeyDown.addHandler { _, args in pressed(args) }
        }
      }

      /// The files dropped on `element`, and whether they fell in `zone`, a part of it. One target
      /// for both: of two nested ones, the outer takes every drop.
      static func observeFiles(
        of element: Element, zone: @escaping @MainActor () -> Element?,
        _ handler: @escaping @MainActor ([URL], Bool) -> Bool
      ) {
        element.allowDrop = true
        element.dragOver.addHandler { _, args in
          if let args, (try? args.dataView.contains(UWP.StandardDataFormats.storageItems)) == true {
            args.acceptedOperation = .copy
            args.handled = true
          }
        }
        element.drop.addHandler { _, args in
          MainActor.assumeIsolated {
            var isInZone = false
            if let field = zone(), let point = try? args?.getPosition(field) {
              let x = Double(point.x)
              let y = Double(point.y)
              isInZone = x >= 0 && y >= 0 && x <= field.actualWidth && y <= field.actualHeight
            }
            guard let args, let items = try? args.dataView.getStorageItemsAsync() else { return }
            args.handled = true
            let deferral = try? args.getDeferral()
            items.completed = { operation, status in
              defer { try? deferral?.complete() }
              guard status == .completed, let files = try? operation?.getResults() else { return }
              let paths = Array(files).compactMap { $0?.path }.filter { !$0.isEmpty }
              Task { @MainActor in _ = handler(paths.map { URL(fileURLWithPath: $0) }, isInZone) }
            }
          }
        }
      }

      static func focus(_ element: Element) {
        _ = try? element.focus(.programmatic)
      }

      /// The keyboard goes to the first control in `element`.
      @discardableResult
      static func focusFirst(in element: Element) -> Bool {
        let first = try? WinUI.FocusManager.findFirstFocusableElement(element)
        return (try? (first as? WinUI.UIElement)?.focus(.keyboard)) ?? false
      }

      /// What a field holds, told to the application or not yet.
      static func text(of element: Element) -> String? {
        (element as? WinUI.TextBox)?.text
      }

      static func editorText(of element: Element) -> String? { text(of: element) }

      static func setEditorText(_ text: String, of element: Element) {
        (element as? WinUI.TextBox)?.text = text
      }

      static func moveCaretToEnd(of element: Element) {
        guard let box = element as? WinUI.TextBox else { return }
        box.selectionStart = Int32(box.text.utf16.count)
      }

      static func hasFocus(_ element: Element) -> Bool {
        element.focusState != .unfocused
      }

      static func setShown(_ isShown: Bool, _ element: Element) {
        element.visibility = isShown ? .visible : .collapsed
      }
    #endif
  }
#endif
