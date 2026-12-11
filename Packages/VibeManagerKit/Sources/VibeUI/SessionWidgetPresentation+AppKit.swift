import AppKit
import VibePresentation

extension SessionWidgetPresentation {
  /// The toolbar button's view, under which the popover opens. `nil` while the button is out of
  /// the toolbar: the popover then opens once it is back.
  var anchor: NSView? {
    get { anchorView as? NSView }
    set { anchorView = newValue }
  }

  /// The popover's header, from which the widget is pulled off. `nil` out of a popover.
  var header: NSView? {
    get { headerView as? NSView }
    set { headerView = newValue }
  }
}
