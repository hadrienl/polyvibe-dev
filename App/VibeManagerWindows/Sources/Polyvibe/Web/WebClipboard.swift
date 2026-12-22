#if os(Linux) || os(Windows)
  #if os(Windows)
    import WinSDK
  #else
    import CGtk
  #endif

  /// Puts a text on the clipboard: an address, a command to install.
  enum WebClipboard {
    @MainActor
    static func copy(_ text: String) {
      #if os(Windows)
        // An owner, without which EmptyClipboard leaves SetClipboardData to fail.
        guard OpenClipboard(GetActiveWindow()) else { return }
        defer { CloseClipboard() }
        EmptyClipboard()
        let units = Array(text.utf16) + [0]
        let bytes = units.count * MemoryLayout<UInt16>.size
        guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(bytes)) else { return }
        guard let destination = GlobalLock(memory) else {
          GlobalFree(memory)
          return
        }
        units.withUnsafeBytes { buffer in
          if let source = buffer.baseAddress {
            destination.copyMemory(from: source, byteCount: bytes)
          }
        }
        GlobalUnlock(memory)
        // CF_UNICODETEXT
        if SetClipboardData(13, memory) == nil { GlobalFree(memory) }
      #else
        guard let display = gdk_display_get_default() else { return }
        gdk_clipboard_set_text(gdk_display_get_clipboard(display), text)
      #endif
    }
  }
#endif
