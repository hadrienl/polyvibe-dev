#if !canImport(Darwin)
  import Foundation
  import VibeApplication

  #if canImport(Glibc)
    import Glibc
  #elseif os(Windows)
    import WinSDK
  #endif

  /// The same user, running this very application, on Windows and Linux (#502).
  ///
  /// The Mac asks each end for its signature (`CodeSigningPeerVerifier`). Windows and Linux builds
  /// are not signed yet (#514): each end asks the system which file the other runs, and requires
  /// its own. When they are, the signature is checked here as well, at the place this type marks.
  ///
  /// - **The user**: `SO_PEERCRED` on Linux, the access token of the process at the other end of
  ///   the pipe on Windows.
  /// - **The process**: the kernel's, recorded when the connection was made. On Linux, a descriptor
  ///   of the process itself (`SO_PEERPIDFD`) shows it still runs once its file is read, so its
  ///   number cannot have passed to another. On Windows, the process is held open while it is
  ///   looked at, and the pipe must still be connected then.
  /// - **The file**: `/proc/<pid>/exe` on Linux, `QueryFullProcessImageNameW` on Windows, compared
  ///   with this process's own (`ExecutableIdentity`). An update that replaces the file in place
  ///   keeps the name, and with it the host; on Windows the installer gives the file still running
  ///   another name first, which is known for what it is (`replacedSuffix`, #513).
  ///
  /// What this does not cover, as on a Mac's development build signed ad hoc: a process of the same
  /// user can already read and write what the user owns, the application's files among them.
  public struct ExecutablePeerVerifier: TerminalHostPeerVerifier {
    private let expected: ExecutableIdentity?

    public init() {
      expected = ExecutableIdentity.current()
    }

    /// Requires `expected` of the peer, rather than this process's own file. For tests.
    init(expected: ExecutableIdentity?) {
      self.expected = expected
    }

    public func accepts(peerOf descriptor: TerminalHostChannel) -> Bool {
      guard let expected else { return false }
      #if os(Windows)
        guard let peer = NamedPipe.peer(of: descriptor),
          peer.user == WindowsAccount.currentUser,
          let image = peer.image
        else { return false }
        // Here, once the builds are signed (#514): the peer's signature, required to be the one
        // this file carries.
        return ExecutableIdentity(path: image) == expected
      #else
        guard let credentials = UnixSocket.peerCredentials(of: descriptor),
          credentials.user == getuid()
        else { return false }
        let processDescriptor = UnixSocket.peerProcessDescriptor(of: descriptor)
        defer {
          if let processDescriptor { _ = Glibc.close(processDescriptor) }
        }
        // Without a descriptor of the process — a kernel before 6.5 —, the moment it started,
        // which a process given the same number later would not share.
        let started =
          processDescriptor == nil ? Self.startTime(of: credentials.process) : nil
        guard processDescriptor != nil || started != nil,
          let identity = ExecutableIdentity.of(processIdentifier: credentials.process),
          identity == expected
        else { return false }
        // Read through its number: the process must still be the one that connected. A descriptor
        // of a process becomes readable once it has exited, and its number can be another's then.
        if let processDescriptor {
          var poll = pollfd(fd: processDescriptor, events: Int16(POLLIN), revents: 0)
          guard Glibc.poll(&poll, 1, 0) == 0 else { return false }
        } else {
          guard Self.startTime(of: credentials.process) == started else { return false }
        }
        // Here, once the builds are signed (#514): the peer's signature.
        return true
      #endif
    }

    #if os(Linux)
      /// When process `processIdentifier` started, in clock ticks since boot (`/proc/<pid>/stat`,
      /// field 22, read past the name, which may hold spaces and parentheses).
      static func startTime(of processIdentifier: Int32) -> UInt64? {
        guard
          let text = try? String(
            contentsOfFile: "/proc/\(processIdentifier)/stat", encoding: .utf8),
          let end = text.lastIndex(of: ")")
        else { return nil }
        let fields = text[text.index(after: end)...].split(separator: " ")
        // Field 3, the state, is the first after the name.
        guard fields.count > 19 else { return nil }
        return UInt64(fields[19])
      }
    #endif
  }

  /// What a process runs, as the verifier compares it.
  struct ExecutableIdentity: Equatable, Sendable {
    /// The file's path. For an AppImage, its path inside the image.
    let path: String
    /// Whether the file is inside a mounted AppImage.
    let isInsideAppImage: Bool

    init(path: String, isInsideAppImage: Bool = false) {
      #if os(Windows)
        // Windows names a file without regard to case, with either slash.
        self.path = Self.withoutReplacedSuffix(
          path.replacingOccurrences(of: "/", with: "\\").lowercased())
      #else
        self.path = path
      #endif
      self.isInsideAppImage = isInsideAppImage
    }

    #if os(Windows)
      /// What `Scripts/windows/installer.iss` adds, with a number, to the name of a program that runs
      /// while it installs over it: Windows does not let that file be written, but lets it be
      /// renamed, and then gives the process its new name. `polyvibe.exe.1.replaced` is the
      /// `polyvibe.exe` of the version before.
      static let replacedSuffix = ".replaced"

      private static func withoutReplacedSuffix(_ path: String) -> String {
        guard path.hasSuffix(replacedSuffix) else { return path }
        let numbered = path.dropLast(replacedSuffix.count)
        guard let dot = numbered.lastIndex(of: ".") else { return path }
        let number = numbered[numbered.index(after: dot)...]
        guard !number.isEmpty, number.allSatisfy({ $0.isASCII && $0.isNumber }) else { return path }
        return String(numbered[..<dot])
      }
    #endif

    /// This process's own.
    static func current() -> ExecutableIdentity? {
      let probe = SystemProcessLivenessProbe()
      guard let executable = probe.imagePath(of: currentProcessIdentifier) else { return nil }
      #if os(Linux)
        return make(
          executable: executable,
          applicationDirectory: ProcessInfo.processInfo.environment["APPDIR"])
      #else
        return ExecutableIdentity(path: executable)
      #endif
    }

    #if os(Linux)
      /// Another process's, read from `/proc`: the file it runs and, when it runs from an AppImage,
      /// the folder the image is mounted at.
      static func of(processIdentifier: Int32) -> ExecutableIdentity? {
        guard
          let executable = SystemProcessLivenessProbe().imagePath(of: processIdentifier)
        else { return nil }
        let environment = FileManager.default.contents(atPath: "/proc/\(processIdentifier)/environ")
        return make(
          executable: executable,
          applicationDirectory: environment.flatMap { variable("APPDIR", in: $0) })
      }

      /// An AppImage mounts itself at a new folder at each launch (`/tmp/.mount_…`), and the runtime
      /// names it in `APPDIR`: the file is known by its path inside the image, so that the host a
      /// version left running is taken back by the next one, from another image as well.
      static func make(executable: String, applicationDirectory: String?) -> ExecutableIdentity {
        if let applicationDirectory, applicationDirectory.hasPrefix("/") {
          let root =
            URL(fileURLWithPath: applicationDirectory, isDirectory: true)
            .resolvingSymlinksInPath().path
          let prefix = root.hasSuffix("/") ? root : root + "/"
          if executable.hasPrefix(prefix) {
            return ExecutableIdentity(
              path: String(executable.dropFirst(prefix.count)), isInsideAppImage: true)
          }
        }
        return ExecutableIdentity(path: executable)
      }

      /// The value of `name` in an environment as `/proc/<pid>/environ` holds it: `NAME=value`
      /// entries, each ended by a zero.
      static func variable(_ name: String, in environment: Data) -> String? {
        let prefix = Array((name + "=").utf8)
        for entry in environment.split(separator: 0) where entry.starts(with: prefix) {
          return String(decoding: entry.dropFirst(prefix.count), as: UTF8.self)
        }
        return nil
      }
    #endif
  }

  #if os(Linux)
    /// The AppImage this process runs from, if any: the image's file (`APPIMAGE`) and the folder
    /// it is mounted at (`APPDIR`), both set by the AppImage runtime. A program started from the
    /// terminal of another application's AppImage has the other's: it must run from that folder.
    struct AppImage {
      let image: String
      let mountPoint: String

      static var current: AppImage? {
        guard
          let image = make(
            environment: ProcessInfo.processInfo.environment,
            executable: SystemProcessLivenessProbe().imagePath(of: getpid())),
          FileManager.default.isExecutableFile(atPath: image.image)
        else { return nil }
        return image
      }

      static func make(environment: [String: String], executable: String?) -> AppImage? {
        guard let executable,
          let image = environment["APPIMAGE"], image.hasPrefix("/"),
          let mountPoint = environment["APPDIR"], mountPoint.hasPrefix("/"),
          ExecutableIdentity.make(executable: executable, applicationDirectory: mountPoint)
            .isInsideAppImage
        else { return nil }
        return AppImage(image: image, mountPoint: mountPoint)
      }
    }
  #endif
#endif
