#if os(Windows)
  import WinSDK

  /// One end of a connection to or from the terminal host: a named pipe's handle on Windows
  /// (#502), a Unix-domain socket's descriptor elsewhere.
  public typealias TerminalHostChannel = HANDLE
#else
  /// One end of a connection to or from the terminal host: a Unix-domain socket's descriptor, a
  /// named pipe's handle on Windows (#502).
  public typealias TerminalHostChannel = Int32
#endif

/// The calls the client makes to reach a host, whichever the transport.
enum TerminalHostTransport {
  /// A channel connected to the host of `location`, or `nil` when nothing listens there.
  static func connect(to location: TerminalHostLocation) -> TerminalHostChannel? {
    #if os(Windows)
      location.pipeName.flatMap(NamedPipe.connect(to:))
    #else
      UnixSocket.connect(to: location.socketPath)
    #endif
  }

  /// Closes a channel never handed to a connection.
  static func close(_ channel: TerminalHostChannel) {
    #if os(Windows)
      _ = CloseHandle(channel)
    #else
      UnixSocket.close(channel)
    #endif
  }
}
