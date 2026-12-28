import Foundation

/// The words of the palette of requests on Windows and Linux (#497), the Mac's own.
public enum RequestWording {
  public static var pendingRequests: String {
    String(
      localized: "Pending Requests", bundle: .module,
      comment: "The title of the palette of requests.")
  }

  public static func pending(_ count: Int) -> String {
    String(
      localized: "Pending requests: \(count)", bundle: .module,
      comment: "The button of the requests, while the sidebar that holds them is folded.")
  }

  public static func waiting(_ count: Int) -> String {
    String(
      localized: "\(count) waiting", bundle: .module, comment: "The folded palette of requests.")
  }

  public static var fold: String { String(localized: "Fold the requests", bundle: .module) }

  public static var unfold: String { String(localized: "Show the requests", bundle: .module) }

  static var previous: String { String(localized: "Previous request", bundle: .module) }

  static var next: String { String(localized: "Next request", bundle: .module) }

  static var noRequest: String {
    String(
      localized: "No pending request.", bundle: .module,
      comment: "The floating panel of Windows and Linux, while no agent asks anything.")
  }

  public static var openSession: String { String(localized: "Open Session", bundle: .module) }

  public static var openLink: String {
    String(
      localized: "Open Link", bundle: .module, comment: "Opens the page an MCP server asks for.")
  }

  public static var showAll: String {
    String(
      localized: "Show All", bundle: .module, comment: "Unfolds everything a tool was handed.")
  }

  public static var planGoesOn: String {
    String(localized: "The plan goes on in the session.", bundle: .module)
  }

  public static var sendAnswers: String { String(localized: "Send Answers", bundle: .module) }

  public static var send: String { String(localized: "Send", bundle: .module) }

  public static var yourAnswer: String { String(localized: "Your answer", bundle: .module) }

  public static var otherAnswer: String {
    String(
      localized: "Other Answer…", bundle: .module, comment: "Answers a question in free text.")
  }

  static var allow: String {
    String(
      localized: "Allow", bundle: .module, comment: "Allows what an agent asks, this once.")
  }

  static var always: String {
    String(
      localized: "Always", bundle: .module, comment: "Allows what an agent asks, from now on.")
  }

  static var refuse: String {
    String(localized: "Refuse", bundle: .module, comment: "Refuses what an agent asks.")
  }

  static var reject: String {
    String(localized: "Reject", bundle: .module, comment: "Rejects an agent's plan.")
  }

  static var approveAccepting: String {
    String(localized: "Approve, Accepting Edits", bundle: .module)
  }

  static var approveAuto: String { String(localized: "Approve in Auto Mode", bundle: .module) }

  static var approveReviewing: String {
    String(localized: "Approve, Reviewing Each Edit", bundle: .module)
  }

  static var skip: String {
    String(
      localized: "Skip", bundle: .module, comment: "Passes over the update an agent's CLI offers.")
  }

  static var skipVersion: String {
    String(
      localized: "Skip This Version", bundle: .module,
      comment: "Passes over the update an agent's CLI offers, until a newer one.")
  }

  static var trustFolder: String {
    String(
      localized: "Trust This Folder", bundle: .module,
      comment: "Trusts the folder an agent's CLI starts in, as it asks before anything else.")
  }

  static var allowImports: String {
    String(
      localized: "Allow Imports", bundle: .module,
      comment:
        "Lets an agent's CLI read the files its instructions import from outside the folder, as it asks before anything else."
    )
  }

  static var disableImports: String {
    String(
      localized: "Disable Imports", bundle: .module,
      comment:
        "Refuses the files an agent's instructions import from outside the folder: the agent starts without them."
    )
  }

  static var stopsTheTurn: String {
    String(
      localized: "Also interrupts the agent's turn: it waits for your next message.",
      bundle: .module,
      comment: "What refusing a request from the palette does besides refusing.")
  }
}
