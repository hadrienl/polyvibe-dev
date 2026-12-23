#if os(Linux) || os(Windows)
  import SwiftCrossUI

  #if os(Windows)
    import WinUI
    import WinUIBackend
  #else
    import CGtk
    import Gtk
    import GtkBackend
  #endif

  /// SwiftCrossUI's button, with a name (#500). SwiftCrossUI has no accessibility API, and hands
  /// WinUI a button whose content is a panel: UI Automation finds no text in it, and Narrator said
  /// "button" for every one of them. This one takes SwiftCrossUI's place in the whole application;
  /// a menu's items, which are not views, keep `SwiftCrossUI.Button`.
  struct Button: SwiftCrossUI.View {
    let title: String
    /// What a screen reader says, when the title holds a sign or leaves out a state.
    let spoken: String?
    /// Handed the native button each time it is drawn, for what must point at it.
    let native: (@MainActor @Sendable (NativeInput.Element) -> Void)?
    let action: @MainActor @Sendable () -> Void

    init(
      _ title: String, spoken: String? = nil,
      native: (@MainActor @Sendable (NativeInput.Element) -> Void)? = nil,
      action: @escaping @MainActor @Sendable () -> Void
    ) {
      self.title = title
      self.spoken = spoken
      self.native = native
      self.action = action
    }

    var body: some SwiftCrossUI.View {
      let name = spoken ?? title
      let native = native
      SwiftCrossUI.Button(title, action: action)
        .inspect([.onCreate, .afterUpdate]) { button in
          NativeAccessibility.setLabel(name, of: button)
          native?(button)
        }
    }
  }

  /// SwiftCrossUI's toggle, with a name: its checkbox is a text and a box beside it, which nothing
  /// ties together. A menu's items keep `SwiftCrossUI.Toggle`.
  struct Toggle: SwiftCrossUI.View {
    let title: String
    let spoken: String?
    let isOn: SwiftCrossUI.Binding<Bool>

    init(_ title: String, spoken: String? = nil, isOn: SwiftCrossUI.Binding<Bool>) {
      self.title = title
      self.spoken = spoken
      self.isOn = isOn
    }

    var body: some SwiftCrossUI.View {
      SwiftCrossUI.Toggle(title, isOn: isOn).spoken(spoken ?? title)
    }
  }

  extension SwiftCrossUI.View {
    /// What a screen reader calls the control in this view: a field whose title is a text above
    /// it, a menu, a picker. The first control found, however many containers are around it.
    func spoken(_ name: String) -> some SwiftCrossUI.View {
      inspect([.onCreate, .afterUpdate]) { NativeAccessibility.setLabel(name, ofControlIn: $0) }
    }
  }

  extension NativeAccessibility {
    #if os(Windows)
      static func setLabel(_ label: String, ofControlIn element: WinUI.FrameworkElement) {
        if let control = control(in: element) { setLabel(label, of: control) }
      }

      private static func control(in element: WinUI.FrameworkElement) -> WinUI.FrameworkElement? {
        guard let panel = element as? WinUI.Panel else {
          return element is WinUI.TextBlock ? nil : element
        }
        guard let children = panel.children else { return nil }
        for index in 0..<children.count {
          if let child = children[index] as? WinUI.FrameworkElement,
            let found = control(in: child)
          {
            return found
          }
        }
        return nil
      }
    #else
      static func setLabel(_ label: String, ofControlIn widget: Gtk.Widget) {
        guard let control = control(in: widget.widgetPointer) else { return }
        setLabel(label, of: control)
        // The keyboard goes to the button inside a drop-down, which says the choice made: what it
        // is the choice of is its description.
        if isA(control, gtk_drop_down_get_type()), let button = gtk_widget_get_first_child(control)
        {
          setText(label, GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, of: button)
        }
      }

      /// An entry and a drop-down hold the widget that takes the keyboard; the name is theirs.
      private static func control(in widget: WidgetPointer) -> WidgetPointer? {
        if gtk_widget_get_focusable(widget) != 0 || isA(widget, gtk_editable_get_type())
          || isA(widget, gtk_drop_down_get_type())
        {
          return widget
        }
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
          if let found = control(in: current) { return found }
          child = gtk_widget_get_next_sibling(current)
        }
        return nil
      }

      private static func isA(_ widget: WidgetPointer, _ type: GType) -> Bool {
        widget.withMemoryRebound(to: GTypeInstance.self, capacity: 1) {
          g_type_check_instance_is_a($0, type) != 0
        }
      }
    #endif
  }
#endif
