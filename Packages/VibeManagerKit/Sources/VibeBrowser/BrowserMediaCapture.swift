/// What a page asks to capture.
public enum BrowserMediaRequest: Hashable, Sendable {
  case microphone
  case camera
  case cameraAndMicrophone

  /// As a line of the page's console names it.
  var name: String {
    switch self {
    case .microphone: "Microphone"
    case .camera, .cameraAndMicrophone: "Camera"
    }
  }
}

/// What the page gets.
public enum BrowserMediaDecision: Equatable, Sendable {
  /// The engine asks the user itself.
  case prompt
  case grant
  case deny
}

/// What a page that asks for the microphone or the camera gets (#315).
///
/// On the Mac, the microphone only: the application declares no use of the camera. A page of the
/// user's is asked by WebKit, then by macOS the first time; a page the agent drives is asked by the
/// question of the agent's effects (#241), so that the agent never opens the microphone of a page
/// unasked. WebKit keeps a grant for the document's life: what the page does with it afterwards,
/// whoever drives it, is not asked again (ADR 0023).
///
/// On Windows and Linux (#506), the camera too, and the session asks for every page: WebKitGTK has
/// no question of its own, and WebView2's would not look like the rest.
public enum BrowserMediaCapture {
  /// What differs between the engines.
  public struct Rules: Equatable, Sendable {
    /// Whether pages may have the camera, once the user agreed.
    public var allowsCamera: Bool
    /// Whether the engine asks for a page of the user's.
    public var enginePrompts: Bool

    public init(allowsCamera: Bool, enginePrompts: Bool) {
      self.allowsCamera = allowsCamera
      self.enginePrompts = enginePrompts
    }

    public static let mac = Rules(allowsCamera: false, enginePrompts: true)
    public static let desktop = Rules(allowsCamera: true, enginePrompts: false)
  }

  enum Decision: Equatable {
    /// WebKit asks the user, in a sheet of the window.
    case prompt
    /// The question of the agent's effects asks the user.
    case askUser
    /// Refused without a question; the page is told why in its console.
    case deny(reason: String)
  }

  static func decide(
    request: BrowserMediaRequest, asksBeforeEffects: Bool, isOnScreen: Bool,
    rules: Rules = .mac
  ) -> Decision {
    guard request == .microphone || rules.allowsCamera else {
      return .deny(reason: "Camera refused: Polyvibe gives pages the microphone only.")
    }
    if asksBeforeEffects { return .askUser }
    // The question would open out of sight, and the page would wait for ever.
    guard isOnScreen else {
      return .deny(reason: "\(request.name) refused: the tab is not shown.")
    }
    return rules.enginePrompts ? .prompt : .askUser
  }
}
