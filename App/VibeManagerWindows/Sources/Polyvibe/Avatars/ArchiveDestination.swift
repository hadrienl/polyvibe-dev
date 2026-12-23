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

  /// The system's own panel to say where an avatar's archive (#510) or a sound (#508) is written:
  /// SwiftCrossUI's offers text files only on Windows. `kind` is the file's, as its extension says
  /// it. `chosen` is given `nil` for a place that is no folder of
  /// this computer: nothing can be written there.
  @MainActor
  enum ArchiveDestination {
    #if os(Windows)
      static func choose(
        over window: NativeWindow?, named name: String, kind: String = "ZIP",
        _ chosen: @escaping @MainActor (URL?) -> Void
      ) {
        func text(_ string: String) -> [UInt16] { Array(string.utf16) + [0] }
        let title = text(AvatarPageWording.export)
        let button = text(AvatarPageWording.save)
        let kindName = text(kind)
        let file = text(name)
        let pathExtension = text(kind.lowercased())
        // After the click that asked for it, as `FolderChooser` does.
        NativeHooks.afterIdle {
          let owner = window?.getHWND().map { UnsafeMutableRawPointer($0) }
          guard
            let path = polyvibe_choose_destination(
              owner, title, button, file, kindName, pathExtension)
          else { return }
          defer { polyvibe_folder_free(path) }
          chosen(URL(fileURLWithPath: String(decodingCString: path, as: UTF16.self)))
        }
      }
    #else
      private final class Answer {
        let chosen: @MainActor (URL?) -> Void
        init(_ chosen: @escaping @MainActor (URL?) -> Void) { self.chosen = chosen }
      }

      static func choose(
        over window: NativeWindow?, named name: String, kind: String = "ZIP",
        _ chosen: @escaping @MainActor (URL?) -> Void
      ) {
        guard let dialog = gtk_file_dialog_new() else { return }
        gtk_file_dialog_set_title(dialog, AvatarPageWording.export)
        gtk_file_dialog_set_accept_label(dialog, AvatarPageWording.save)
        gtk_file_dialog_set_initial_name(dialog, name)
        let parent = window.map {
          UnsafeMutableRawPointer($0.widgetPointer).assumingMemoryBound(to: GtkWindow.self)
        }
        gtk_file_dialog_save(
          dialog, parent, nil,
          { source, result, data in
            guard let data else { return }
            let answer = Unmanaged<Answer>.fromOpaque(data).takeRetainedValue()
            guard let source,
              let file = gtk_file_dialog_save_finish(OpaquePointer(source), result, nil)
            else { return }
            defer { g_object_unref(UnsafeMutableRawPointer(file)) }
            let path = g_file_get_path(file)
            defer { g_free(path) }
            let url = path.map { URL(fileURLWithPath: String(cString: $0)) }
            MainActor.assumeIsolated { answer.chosen(url) }
          }, Unmanaged.passRetained(Answer(chosen)).toOpaque())
        g_object_unref(UnsafeMutableRawPointer(dialog))
      }
    #endif
  }
#endif
