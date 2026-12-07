#if os(Windows)
  import WinSDK

  /// What Windows says of its processes (#485): what Mach and `proc_pidinfo` say on the Mac.
  enum WindowsProcesses {
    /// The process that started this one, from a Toolhelp snapshot. Its number may since have gone
    /// to another process: its start time tells.
    static func parent(of processIdentifier: pid_t) -> pid_t? {
      let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
      guard let snapshot, snapshot != INVALID_HANDLE_VALUE else { return nil }
      defer { _ = CloseHandle(snapshot) }
      var entry = PROCESSENTRY32W()
      entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
      guard Process32FirstW(snapshot, &entry).boolValue else { return nil }
      repeat {
        if entry.th32ProcessID == DWORD(bitPattern: processIdentifier) {
          return pid_t(bitPattern: entry.th32ParentProcessID)
        }
      } while Process32NextW(snapshot, &entry).boolValue
      return nil
    }

    /// When the process started, and the CPU time it used, in 100 ns units: the start since 1601.
    static func times(of process: HANDLE) -> (creation: UInt64, kernel: UInt64, user: UInt64)? {
      var creation = FILETIME()
      var exit = FILETIME()
      var kernel = FILETIME()
      var user = FILETIME()
      guard GetProcessTimes(process, &creation, &exit, &kernel, &user).boolValue else {
        return nil
      }
      return (creation.value, kernel.value, user.value)
    }
  }

  extension FILETIME {
    fileprivate var value: UInt64 {
      UInt64(dwHighDateTime) << 32 | UInt64(dwLowDateTime)
    }
  }
#endif
