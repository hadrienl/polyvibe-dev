#if os(Windows)
  import Foundation
  import WinSDK

  /// What the detection of the agents reads of Windows itself (#880).
  enum WindowsRegistry {
    static func environment() -> AgentSearchEnvironment.Registry {
      AgentSearchEnvironment.Registry(
        machine: values(
          of: HKEY_LOCAL_MACHINE,
          #"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"#),
        user: values(of: HKEY_CURRENT_USER, "Environment"))
    }

    /// Whether a Linux distribution the user may work in is installed in WSL. Nothing is started:
    /// asking `wsl.exe` would start its virtual machine.
    static func hasLinuxDistribution() -> Bool {
      let path = #"Software\Microsoft\Windows\CurrentVersion\Lxss"#
      guard let key = open(HKEY_CURRENT_USER, path) else { return false }
      defer { _ = RegCloseKey(key) }
      var index: DWORD = 0
      while true {
        var name = [UInt16](repeating: 0, count: 256)
        var length = DWORD(name.count)
        guard RegEnumKeyExW(key, index, &name, &length, nil, nil, nil, nil) == ERROR_SUCCESS
        else { return false }
        index += 1
        let subkey = String(decoding: name[..<Int(length)], as: UTF16.self)
        // Docker Desktop's own have no user in them.
        if let distribution = values(of: HKEY_CURRENT_USER, path + "\\" + subkey)[
          "DistributionName"], !distribution.lowercased().hasPrefix("docker-desktop")
        {
          return true
        }
      }
    }

    /// Whether the file is an execution alias: a reparse point of the Store's own kind, which the
    /// calls that open a file refuse to follow.
    static func isStoreAlias(_ path: String) -> Bool {
      var data = WIN32_FIND_DATAW()
      let handle = path.withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
      guard let handle, handle != INVALID_HANDLE_VALUE else { return false }
      _ = FindClose(handle)
      let isReparsePoint = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
      // `IO_REPARSE_TAG_APPEXECLINK`.
      return isReparsePoint && data.dwReserved0 == 0x8000_001B
    }

    private static func open(_ root: HKEY?, _ path: String) -> HKEY? {
      var key: HKEY?
      let status = path.withCString(encodedAs: UTF16.self) {
        // `KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS`.
        RegOpenKeyExW(root, $0, 0, REGSAM(0x0009), &key)
      }
      return status == ERROR_SUCCESS ? key : nil
    }

    /// The texts of a key, `%VARIABLE%` left as written.
    private static func values(of root: HKEY?, _ path: String) -> [String: String] {
      guard let key = open(root, path) else { return [:] }
      defer { _ = RegCloseKey(key) }
      var values: [String: String] = [:]
      var name = [UInt16](repeating: 0, count: 16384)
      // A `Path` holds 32767 characters at most.
      var data = [UInt8](repeating: 0, count: 65536 + 2)
      var index: DWORD = 0
      while true {
        var nameLength = DWORD(name.count)
        var size = DWORD(data.count)
        var type: DWORD = 0
        let status = RegEnumValueW(key, index, &name, &nameLength, nil, &type, &data, &size)
        guard status == ERROR_SUCCESS || status == ERROR_MORE_DATA else { return values }
        index += 1
        // `REG_SZ` and `REG_EXPAND_SZ`.
        guard status == ERROR_SUCCESS, type == 1 || type == 2 else { continue }
        let units = stride(from: 0, to: Int(size) - 1, by: 2).map {
          UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8
        }
        values[String(decoding: name[..<Int(nameLength)], as: UTF16.self)] =
          String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
      }
    }
  }
#endif
