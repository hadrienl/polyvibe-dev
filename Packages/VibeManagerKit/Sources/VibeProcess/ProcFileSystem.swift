#if os(Linux)
  import Glibc

  /// What Linux says of its processes in `/proc` (#485): what Mach and `proc_pidinfo` say on the
  /// Mac.
  enum ProcFileSystem {
    /// A file of `/proc`, whole. Its size is reported as zero: it is read to its end.
    static func contents(of path: String) -> String? {
      let descriptor = open(path, O_RDONLY | O_CLOEXEC)
      guard descriptor >= 0 else { return nil }
      defer { _ = close(descriptor) }
      var contents: [UInt8] = []
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
          contents += buffer[0..<count]
        } else if count == 0 {
          return String(decoding: contents, as: UTF8.self)
        } else if errno != EINTR {
          return nil
        }
      }
    }

    /// The fields of `/proc/<pid>/stat` from the third, the state, on: the second, the command's
    /// name, may hold spaces and parentheses, and ends at the last `)`. Field `n` of `proc(5)` is
    /// at index `n - 3`.
    static func statFields(of processIdentifier: pid_t) -> [Substring]? {
      guard let stat = contents(of: "/proc/\(processIdentifier)/stat"),
        let nameEnd = stat.lastIndex(of: ")")
      else { return nil }
      return stat[stat.index(after: nameEnd)...].split(separator: " ")
    }

    /// The unit of the times `/proc/<pid>/stat` gives.
    static let clockTicksPerSecond = UInt64(max(1, sysconf(Int32(_SC_CLK_TCK))))

    /// When the system started, in seconds since 1970: `btime` in `/proc/stat`.
    static let bootTime: UInt64? = contents(of: "/proc/stat")?
      .split(separator: "\n")
      .first { $0.hasPrefix("btime ") }
      .flatMap { UInt64($0.dropFirst("btime ".count)) }
  }
#endif
