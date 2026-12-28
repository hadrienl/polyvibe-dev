#if os(Windows) || os(Linux)
  import Foundation
  import VibeApplication
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    import CComposerClipboard
    import UWP
    import WinSDK
    import WinUI
    import WindowsFoundation
  #else
    import CConversationText
    import CGtk
    import Gtk
  #endif

  @MainActor
  enum ComposerInput {
    private enum Key { case enter, tab, up, down, escape }

    private static func handle(_ key: Key, model: ConversationModel?) -> Bool {
      guard let model else { return false }
      switch key {
      case .enter:
        if !model.insertSelectedCommand(onReturn: true), model.canSend {
          Shell.shared.environment.diagnostics.record(.interface, .debug, "ui.send")
          Task { await model.send() }
        }
        return true
      case .tab: return model.insertSelectedCommand()
      case .up: return model.moveCommandSelection(by: -1)
      case .down: return model.moveCommandSelection(by: 1)
      case .escape:
        return SpeechScreen.shared.presentation.escape() || model.dismissCommandSuggestions()
      }
    }

    /// The field connected: its keys and its clipboard are taken once, when it is made.
    /// Whether it is a new one.
    #if os(Linux)
      private static weak var connected: Gtk.Widget?
      static func connectOnce(_ widget: Gtk.Widget, screen: ConversationScreen) -> Bool {
        guard connected !== widget else { return false }
        connected = widget
        screen.composer.attach(widget)
        connect(widget, screen: screen)
        return true
      }
    #else
      private static weak var connected: WinUI.FrameworkElement?
      static func connectOnce(_ widget: WinUI.FrameworkElement, screen: ConversationScreen) -> Bool
      {
        guard connected !== widget else { return false }
        connected = widget
        screen.composer.attach(widget)
        connect(widget, screen: screen)
        return true
      }
    #endif

    /// What the empty field says, as the Mac's composer does: what it is for, or why it takes
    /// nothing now.
    static func placeholder(of model: ConversationModel, agent: String) -> String {
      return switch model.composerState {
      case .ready:
        String(localized: "Write to \(agent)…", bundle: .target("VibeConversationUI"))
      case .answeringQuestion:
        String(localized: "Another answer…", bundle: .target("VibeConversationUI"))
      case .chattingAboutQuestion:
        String(
          localized: "Or write to \(agent) instead…", bundle: .target("VibeConversationUI"))
      case .awaitingAnswer:
        String(localized: "Answer the request first", bundle: .target("VibeConversationUI"))
      case .starting:
        String(
          localized:
            "\(agent) is starting. If it asks something first, answer in the terminal.",
          bundle: .target("VibeConversationUI"))
      case .stopped:
        String(localized: "The session is stopped.", bundle: .target("VibeConversationUI"))
      case .unavailable:
        String(
          localized: "Write to the agent in the terminal.", bundle: .target("VibeConversationUI"))
      }
    }

    #if os(Linux)
      /// The composer's field on screen, for the interface proof: its words read from the widget.
      private static weak var proofField: Gtk.Widget?
      static var showsPlaceholderForProof: Bool {
        proofField.map { polyvibe_composer_shows_placeholder($0.widgetPointer) != 0 } ?? false
      }

      /// The field drawn as it is now: outlined, its words, open or closed.
      static func show(_ widget: Gtk.Widget, placeholder: String, isEditable: Bool) {
        polyvibe_composer_state(widget.widgetPointer, placeholder, isEditable ? 1 : 0)
        if !placeholder.isEmpty { proofField = widget }
      }
    #else
      private static weak var proofField: WinUI.TextBox?
      static var showsPlaceholderForProof: Bool {
        proofField.map { !$0.placeholderText.isEmpty && $0.text.isEmpty } ?? false
      }

      /// The field's words; WinUI draws its outline, and greys it while it is closed.
      static func show(_ widget: WinUI.FrameworkElement, placeholder: String, isEditable _: Bool) {
        guard let box = widget as? WinUI.TextBox, box.placeholderText != placeholder else { return }
        box.placeholderText = placeholder
        if !placeholder.isEmpty { proofField = box }
      }
    #endif

    /// Another field of several lines, in a card with its buttons: without a box of its own, its
    /// words shown in it while it is empty.
    static func frame(_ widget: NativeInput.Element, placeholder: String) {
      #if os(Linux)
        NativeLook.add("polyvibe-frameless", to: widget.widgetPointer)
        polyvibe_composer_state(widget.widgetPointer, placeholder, 1)
      #else
        guard let box = widget as? WinUI.TextBox else { return }
        NativeLook.makeFrameless(box)
        if box.placeholderText != placeholder { box.placeholderText = placeholder }
      #endif
    }

    #if os(Linux)
      private static func connect(_ widget: Gtk.Widget, screen: ConversationScreen) {
        NativeLook.add("polyvibe-frameless", to: widget.widgetPointer)
        polyvibe_composer_connect(
          widget.widgetPointer,
          { symbol in
            MainActor.assumeIsolated {
              let key: Key
              switch Int32(bitPattern: symbol) {
              case GDK_KEY_Return, GDK_KEY_KP_Enter: key = .enter
              case GDK_KEY_Tab: key = .tab
              case GDK_KEY_Up: key = .up
              case GDK_KEY_Down: key = .down
              case GDK_KEY_Escape: key = .escape
              default: return 0
              }
              // Qualified: a bare `handle` captures `Self`, which a C function pointer cannot.
              let model = Shell.shared.conversation.reader.model
              return ComposerInput.handle(key, model: model) ? 1 : 0
            }
          },
          { path in
            guard let path else { return }
            MainActor.assumeIsolated {
              Shell.shared.conversation.reader.model?.attach([
                URL(fileURLWithPath: String(cString: path))
              ])
            }
          },
          {
            // An address crosses the isolation boundary: a pointer is not Sendable.
            let address = MainActor.assumeIsolated { () -> UInt in
              guard let model = Shell.shared.conversation.reader.model else { return 0 }
              return UInt(bitPattern: Unmanaged.passRetained(model).toOpaque())
            }
            return UnsafeMutableRawPointer(bitPattern: address)
          },
          { context, bytes, length in
            guard let context else { return }
            let model = Unmanaged<ConversationModel>.fromOpaque(context).takeRetainedValue()
            guard let bytes else { return }
            let data = Data(bytes: bytes, count: Int(length))
            Task { @MainActor in
              await Shell.shared.environment.appModel.attachComposerImage(
                data, suggestedName: "Clipboard.png", to: model.sessionID)
            }
          },
          { context, text, selection in
            guard let context, let text else { return 0 }
            let model = Unmanaged<ConversationModel>.fromOpaque(context).takeUnretainedValue()
            let string = String(cString: text)
            let selectedLength = selection.map { String(cString: $0).utf16.count } ?? 0
            return MainActor.assumeIsolated {
              guard Shell.shared.conversation.reader.model === model else { return 0 }
              return model.acceptsInsertion(
                string, replacing: NSRange(location: 0, length: selectedLength)) ? 1 : 0
            }
          })
      }
    #else
      private static func connect(_ widget: WinUI.FrameworkElement, screen: ConversationScreen) {
        guard let box = widget as? WinUI.TextBox else { return }
        NativeLook.makeFrameless(box)
        // While the field is closed, its words say why: WinUI's own grey for them, 2.5 to 1, is for a
        // label nobody has to read.
        let showWords: @MainActor (WinUI.TextBox) -> Void = { box in
          box.placeholderForeground = WinUI.SolidColorBrush(
            NativePalette.color(.secondary, isDark: box.actualTheme == .dark))
        }
        showWords(box)
        box.actualThemeChanged.addHandler { [weak box] _, _ in
          MainActor.assumeIsolated { if let box { showWords(box) } }
        }
        var composing = false
        box.textCompositionStarted.addHandler { _, _ in composing = true }
        box.textCompositionEnded.addHandler { _, _ in composing = false }
        box.previewKeyDown.addHandler { _, args in
          MainActor.assumeIsolated {
            guard let args, !composing, GetKeyState(VK_SHIFT) >= 0,
              GetKeyState(VK_CONTROL) >= 0, GetKeyState(VK_MENU) >= 0
            else { return }
            let key: Key
            switch args.key {
            case .enter: key = .enter
            case .tab: key = .tab
            case .up: key = .up
            case .down: key = .down
            case .escape: key = .escape
            default: return
            }
            if key != .escape { screen.composer.hearTyped() }
            if handle(key, model: screen.reader.model) { args.handled = true }
          }
        }
        box.allowDrop = true
        box.dragOver.addHandler { _, args in
          if let args, (try? args.dataView.contains(UWP.StandardDataFormats.storageItems)) == true {
            args.acceptedOperation = .copy
            args.handled = true
          }
        }
        box.drop.addHandler { _, args in
          MainActor.assumeIsolated {
            guard let args, let model = screen.reader.model,
              let items = try? args.dataView.getStorageItemsAsync()
            else { return }
            args.handled = true
            let deferral = try? args.getDeferral()
            items.completed = { operation, status in
              defer { try? deferral?.complete() }
              guard status == .completed, let files = try? operation?.getResults() else { return }
              let paths = Array(files).compactMap { $0?.path }.filter { !$0.isEmpty }
              Task { @MainActor in model.attach(paths.map { URL(fileURLWithPath: $0) }) }
            }
          }
        }
        box.paste.addHandler { [weak box] _, args in
          MainActor.assumeIsolated {
            var length = 0
            guard let box, let args, let model = screen.reader.model else { return }
            if !IsClipboardFormatAvailable(UINT(CF_BITMAP)), OpenClipboard(nil) {
              let text: String? = {
                defer { CloseClipboard() }
                guard let memory = GetClipboardData(UINT(CF_UNICODETEXT)),
                  let pointer = GlobalLock(memory)
                else { return nil }
                defer { GlobalUnlock(memory) }
                return String(
                  decodingCString: pointer.assumingMemoryBound(to: UInt16.self), as: UTF16.self)
              }()
              if let text,
                !model.acceptsInsertion(
                  text,
                  replacing: NSRange(
                    location: Int(box.selectionStart), length: Int(box.selectionLength)))
              {
                args.handled = true
              }
              return
            }
            guard let bytes = polyvibe_clipboard_bitmap(&length)
            else { return }
            let data = Data(bytesNoCopy: bytes, count: length, deallocator: .free)
            args.handled = true
            Task {
              await Shell.shared.environment.appModel.attachComposerImage(
                data, suggestedName: "Clipboard.bmp", to: model.sessionID)
            }
          }
        }
      }
    #endif
  }
#endif
