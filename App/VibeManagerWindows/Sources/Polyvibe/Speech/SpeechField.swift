#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication

  #if os(Windows)
    import WinUI
  #else
    import CGtk
    import Gtk
  #endif

  /// The composer's native field, for what was dictated (#511): inserted at its caret, as the Mac
  /// does, once the user has put one there, at its end otherwise; and the keyboard given back to
  /// it, the click on the microphone having taken it.
  @MainActor
  final class SpeechField {
    /// The field had the keyboard since its conversation is on screen: its caret is the user's.
    /// Otherwise it may be anywhere: the toolkits move it when the draft is put in.
    private var hasCaret = false

    /// Another conversation's draft is in the field, or about to be.
    func forgetCaret() {
      hasCaret = false
      // It may keep the keyboard, which then says nothing more: its caret is put at the end, and is
      // the user's from there.
      NativeHooks.afterDelay(seconds: 0.1) { [weak self] in
        guard let self, !hasCaret, hasKeyboard else { return }
        useCaret()
      }
    }

    /// The caret the user put, or the end of the text.
    func useCaret() {
      guard !hasCaret else { return }
      moveCaretToEnd()
      hasCaret = true
    }

    #if os(Linux)
      private var view: UnsafeMutablePointer<GtkTextView>?

      func connect(_ widget: Gtk.Widget) {
        let pointer = widget.widgetPointer
        view = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: GtkTextView.self)
        hasCaret = false
        guard let focus = gtk_event_controller_focus_new() else { return }
        GtkSignals.onVoid(UnsafeMutableRawPointer(focus), "enter") { [weak self] in
          self?.hasCaret = true
        }
        // The field may leave the window for good, its conversation closed.
        GtkSignals.onVoid(UnsafeMutableRawPointer(pointer), "destroy") { [weak self] in
          guard let self, let view = self.view,
            UnsafeMutableRawPointer(view) == UnsafeMutableRawPointer(pointer)
          else { return }
          self.view = nil
        }
        gtk_widget_add_controller(pointer, focus)
      }

      private var hasKeyboard: Bool {
        view.map { gtk_widget_has_focus(Self.widget($0)) != 0 } ?? false
      }

      private static func widget(
        _ view: UnsafeMutablePointer<GtkTextView>
      ) -> UnsafeMutablePointer<GtkWidget> {
        UnsafeMutableRawPointer(view).assumingMemoryBound(to: GtkWidget.self)
      }

      private func moveCaretToEnd() {
        guard let view, let buffer = gtk_text_view_get_buffer(view) else { return }
        var end = GtkTextIter()
        gtk_text_buffer_get_end_iter(buffer, &end)
        gtk_text_buffer_place_cursor(buffer, &end)
      }

      func focus() {
        guard let view else { return }
        useCaret()
        gtk_widget_grab_focus(Self.widget(view))
      }

      /// Whether there was a field to insert the text in. The keyboard stays where it is, as on the
      /// Mac: the user may be typing elsewhere since, in a terminal for one.
      func insert(_ text: String) -> Bool {
        guard let view, let buffer = gtk_text_view_get_buffer(view) else { return false }
        useCaret()
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_begin_user_action(buffer)
        defer { gtk_text_buffer_end_user_action(buffer) }
        if gtk_text_buffer_get_selection_bounds(buffer, &start, &end) != 0 {
          gtk_text_buffer_delete(buffer, &start, &end)
        } else {
          gtk_text_buffer_get_iter_at_mark(buffer, &start, gtk_text_buffer_get_insert(buffer))
          end = start
        }
        var before = start
        let previous =
          gtk_text_iter_backward_char(&before) != 0
          ? Self.character(gtk_text_iter_get_char(&before)) : nil
        let next =
          gtk_text_iter_is_end(&end) == 0 ? Self.character(gtk_text_iter_get_char(&end)) : nil
        let spaced = DictationTranscript.spaced(text, after: previous, before: next)
        gtk_text_buffer_insert(buffer, &start, spaced, gint(spaced.utf8.count))
        return true
      }

      private static func character(_ code: gunichar) -> Character? {
        Unicode.Scalar(code).map(Character.init)
      }

      /// What the field shows, for the interface proof.
      var shownText: String {
        guard let view, let buffer = gtk_text_view_get_buffer(view) else { return "" }
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &start, &end)
        guard let text = gtk_text_buffer_get_text(buffer, &start, &end, 0) else { return "" }
        defer { g_free(text) }
        return String(cString: text)
      }

      /// The caret put at `offset`, as a click would, for the interface proof.
      func placeCaret(at offset: Int) {
        guard let view, let buffer = gtk_text_view_get_buffer(view) else { return }
        gtk_widget_grab_focus(Self.widget(view))
        var position = GtkTextIter()
        gtk_text_buffer_get_iter_at_offset(buffer, &position, gint(offset))
        gtk_text_buffer_place_cursor(buffer, &position)
      }
    #else
      private weak var box: WinUI.TextBox?

      func connect(_ element: WinUI.FrameworkElement) {
        guard let box = element as? WinUI.TextBox else { return }
        self.box = box
        hasCaret = false
        box.gotFocus.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated { self?.hasCaret = true }
        }
      }

      private var hasKeyboard: Bool { box.map { $0.focusState != .unfocused } ?? false }

      private func moveCaretToEnd() {
        guard let box else { return }
        box.selectionStart = Int32(box.text.utf16.count)
        box.selectionLength = 0
      }

      func focus() {
        guard box != nil else { return }
        useCaret()
        // After the click that asks for it, whose button takes the keyboard.
        NativeHooks.afterIdle { [weak self] in _ = try? self?.box?.focus(.programmatic) }
      }

      /// Whether there was a field to insert the text in. The keyboard stays where it is, as on the
      /// Mac: the user may be typing elsewhere since, in a terminal for one.
      func insert(_ text: String) -> Bool {
        guard let box else { return false }
        useCaret()
        let current = box.text as NSString
        let start = min(Int(box.selectionStart), current.length)
        let end = min(start + Int(box.selectionLength), current.length)
        let previous = current.substring(to: start).last
        let next = current.substring(from: end).first
        let spaced = DictationTranscript.spaced(text, after: previous, before: next)
        // Undone in one step, as what is typed: `selectedText` is the box's own editing.
        box.selectedText = spaced
        box.selectionStart = Int32(start + spaced.utf16.count)
        box.selectionLength = 0
        return true
      }

      /// What the field shows, for the interface proof.
      var shownText: String { box?.text ?? "" }

      /// The caret put at `offset`, as a click would, for the interface proof.
      func placeCaret(at offset: Int) {
        guard let box else { return }
        _ = try? box.focus(.programmatic)
        box.selectionStart = Int32(offset)
        box.selectionLength = 0
      }
    #endif
  }
#endif
