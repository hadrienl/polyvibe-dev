#if os(Linux) || os(Windows)
  import Foundation
  import VibePresentation

  #if os(Windows)
    import CFolderPicker
    import WinUI
    import WinUIBackend
  #else
    import CGtk
    import Gtk
  #endif

  /// The system's own panel to choose a folder (#497): `IFileOpenDialog` on Windows, and on Linux
  /// `GtkFileDialog`, which GTK hands to the desktop's portal where there is one. SwiftCrossUI's
  /// open dialog chooses files only on both.
  @MainActor
  enum FolderChooser {
    #if os(Windows)
      /// The dialog runs its own loop on the window's thread, as every Win32 dialog does.
      static func choose(
        over window: NativeWindow?, startingAt folder: String?,
        _ chosen: @escaping @MainActor (String) -> Void
      ) {
        let title = Array(CreationWording.chooseFolder.utf16) + [0]
        let button = Array(CreationWording.chooseButton.utf16) + [0]
        let initial = folder.map { Array($0.utf16) + [0] }
        // After the click that asked for it: a dialog's loop inside XAML's event would hold it.
        NativeHooks.afterIdle {
          let owner = window?.getHWND().map { UnsafeMutableRawPointer($0) }
          let path =
            initial.map { polyvibe_choose_folder(owner, title, button, $0) }
            ?? polyvibe_choose_folder(owner, title, button, nil)
          guard let path else { return }
          defer { polyvibe_folder_free(path) }
          chosen(String(decodingCString: path, as: UTF16.self))
        }
      }
    #else
      private final class Answer {
        let chosen: @MainActor (String) -> Void
        init(_ chosen: @escaping @MainActor (String) -> Void) { self.chosen = chosen }
      }

      static func choose(
        over window: NativeWindow?, startingAt folder: String?,
        _ chosen: @escaping @MainActor (String) -> Void
      ) {
        guard let dialog = gtk_file_dialog_new() else { return }
        gtk_file_dialog_set_title(dialog, CreationWording.chooseFolder)
        gtk_file_dialog_set_accept_label(dialog, CreationWording.chooseButton)
        if let folder, let file = g_file_new_for_path(folder) {
          gtk_file_dialog_set_initial_folder(dialog, file)
          g_object_unref(UnsafeMutableRawPointer(file))
        }
        let parent = window.map {
          UnsafeMutableRawPointer($0.widgetPointer).assumingMemoryBound(to: GtkWindow.self)
        }
        gtk_file_dialog_select_folder(
          dialog, parent, nil,
          { source, result, data in
            guard let data else { return }
            let answer = Unmanaged<Answer>.fromOpaque(data).takeRetainedValue()
            guard let source,
              let file = gtk_file_dialog_select_folder_finish(OpaquePointer(source), result, nil)
            else { return }
            defer { g_object_unref(UnsafeMutableRawPointer(file)) }
            // A folder with no path — a phone, a server not mounted — cannot run an agent.
            guard let path = g_file_get_path(file) else { return }
            defer { g_free(path) }
            let name = String(cString: path)
            MainActor.assumeIsolated { answer.chosen(name) }
          }, Unmanaged.passRetained(Answer(chosen)).toOpaque())
        g_object_unref(UnsafeMutableRawPointer(dialog))
      }
    #endif
  }
#endif
