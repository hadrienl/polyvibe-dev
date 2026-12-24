import Foundation

#if canImport(Darwin)
  import Darwin

  /// A process's arguments, as the kernel keeps them: what a terminal's command or an agent was
  /// started with (#43, #352).
  public enum ProcessArguments {
    /// `KERN_PROCARGS2`: the argument count, the executable's path, padding, then the arguments.
    public static func of(_ processIdentifier: pid_t) -> [String]? {
      var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, processIdentifier]
      var size = 0
      guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
        return nil
      }
      var buffer = [UInt8](repeating: 0, count: size)
      guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0 else { return nil }
      let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
      guard count > 0 else { return nil }
      var index = MemoryLayout<Int32>.size
      // The executable's path, then the NULs that pad it.
      while index < size, buffer[index] != 0 { index += 1 }
      while index < size, buffer[index] == 0 { index += 1 }
      var arguments: [String] = []
      while index < size, arguments.count < Int(count) {
        let start = index
        while index < size, buffer[index] != 0 { index += 1 }
        arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
        index += 1
      }
      return arguments
    }
  }
#elseif os(Windows)
  import WinSDK

  /// A process's arguments (#484). Windows keeps another process's command line in that process's
  /// own memory, out of reach without reading it: only this process's own is answered, from
  /// `GetCommandLineW` split as Windows splits it.
  public enum ProcessArguments {
    public static func of(_ processIdentifier: Int32) -> [String]? {
      guard processIdentifier > 0, DWORD(processIdentifier) == GetCurrentProcessId() else {
        return nil
      }
      var count: Int32 = 0
      guard let arguments = CommandLineToArgvW(GetCommandLineW(), &count) else { return nil }
      defer { LocalFree(arguments) }
      return (0..<Int(count)).compactMap { index in
        arguments[index].map { String(decodingCString: $0, as: UTF16.self) }
      }
    }
  }
#else
  /// A process's arguments, as the kernel keeps them (#484): `/proc/<pid>/cmdline`, each argument
  /// ended by a NUL.
  public enum ProcessArguments {
    public static func of(_ processIdentifier: Int32) -> [String]? {
      guard processIdentifier > 0,
        let bytes = ProcFile.contents(of: "/proc/\(processIdentifier)/cmdline")
      else { return nil }
      return split(bytes)
    }

    /// `nil` for no bytes: a process that ended and is not reaped yet, or one of the kernel's.
    static func split(_ bytes: [UInt8]) -> [String]? {
      guard !bytes.isEmpty else { return nil }
      var arguments = bytes.split(separator: 0, omittingEmptySubsequences: false).map {
        String(decoding: $0, as: UTF8.self)
      }
      // The NUL that ends the last argument.
      if bytes.last == 0 { arguments.removeLast() }
      return arguments
    }
  }
#endif
