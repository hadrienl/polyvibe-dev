#if os(Linux)
  import Foundation
  import Glibc
  import VibeApplication

  /// Reads a side terminal's shell from `/proc` (#504), as `DarwinShellProcessInspector` reads it
  /// from the Mac's kernel: the folder it is in, and the command its terminal runs in the
  /// foreground.
  ///
  /// The shell leads the process group of its terminal. When it runs a command, that command's
  /// group becomes the terminal's foreground group (`tpgid`, field 8 of `/proc/<pid>/stat`); back
  /// at its prompt, the shell's own group (`pgrp`, field 5) is.
  public struct LinuxShellProcessInspector: ShellProcessInspector {
    public init() {}

    /// On a queue of its own, as on the Mac: `/proc/<pid>/cwd` on a folder of a network volume
    /// that went away can block its thread.
    public func inspect(processIdentifier: Int32) async -> ShellProcessSnapshot? {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          continuation.resume(returning: Self.inspectBlocking(processIdentifier))
        }
      }
    }

    static func inspectBlocking(_ processIdentifier: pid_t) -> ShellProcessSnapshot? {
      guard processIdentifier > 0, let groups = groups(of: processIdentifier) else { return nil }
      var command: String?
      if groups.foreground > 0, groups.foreground != groups.own {
        command = commandLine(of: groups.foreground) ?? name(of: groups.foreground)
      }
      return ShellProcessSnapshot(
        currentDirectory: currentDirectory(of: processIdentifier), foregroundCommand: command)
    }

    /// The process's own group and its terminal's foreground group. The second field of `stat`,
    /// the command's name, may hold spaces and parentheses: the fields are counted from the last
    /// `)`, the third field, the state, first.
    static func groups(of processIdentifier: pid_t) -> (own: pid_t, foreground: pid_t)? {
      guard let data = FileManager.default.contents(atPath: "/proc/\(processIdentifier)/stat")
      else { return nil }
      let stat = String(decoding: data, as: UTF8.self)
      guard let nameEnd = stat.lastIndex(of: ")") else { return nil }
      let fields = stat[stat.index(after: nameEnd)...].split(separator: " ")
      guard fields.count > 5, let own = pid_t(fields[2]), let foreground = pid_t(fields[5]) else {
        return nil
      }
      return (own, foreground)
    }

    /// The link `/proc/<pid>/cwd`. A folder since removed reads `/path (deleted)`: it is no folder
    /// any more, and nothing is said of it.
    static func currentDirectory(of processIdentifier: pid_t) -> String? {
      var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
      let length = readlink("/proc/\(processIdentifier)/cwd", &buffer, buffer.count - 1)
      guard length > 0 else { return nil }
      let path = String(
        decoding: buffer.prefix(length).map { UInt8(bitPattern: $0) }, as: UTF8.self)
      return path.hasPrefix("/") && !path.hasSuffix(" (deleted)") ? path : nil
    }

    /// `/proc/<pid>/comm`: the name the kernel keeps, for a process whose arguments are gone.
    static func name(of processIdentifier: pid_t) -> String? {
      guard let data = FileManager.default.contents(atPath: "/proc/\(processIdentifier)/comm")
      else { return nil }
      let name = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
      return name.isEmpty ? nil : name
    }

    /// The command as it was typed, near enough: `npm run dev` rather than `node`.
    static func commandLine(of processIdentifier: pid_t) -> String? {
      guard let arguments = ProcessArguments.of(processIdentifier), !arguments.isEmpty else {
        return nil
      }
      return CommandTitle.make(arguments)
    }
  }
#endif
