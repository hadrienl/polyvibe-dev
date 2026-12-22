import Foundation
import VibeApplication
import VibeDomain

/// The words for where a ticket stands.
package enum TicketTitlesPresentation {
  package static func isShown(_ entry: TicketTitlesModel.Entry) -> Bool {
    switch entry.state {
    case .waiting, .inserted, .alreadyInNotes: return false
    default: return true
    }
  }

  /// A page waiting for the user: a sign-in page, or a ticket not visible to whoever is signed in.
  package static func offersTab(_ state: TicketTitlesModel.State) -> Bool {
    switch state {
    case .signInRequired, .notFound: return true
    default: return false
    }
  }

  package static func canRetry(_ entry: TicketTitlesModel.Entry) -> Bool {
    !entry.state.isSettled && !entry.state.isUnderWay
  }

  package static func symbol(_ state: TicketTitlesModel.State) -> String {
    switch state {
    case .waiting, .reading: return "arrow.down.circle"
    case .signInRequired: return "person.crop.circle.badge.exclamationmark"
    case .inserted, .alreadyInNotes: return "checkmark.circle"
    default: return "exclamationmark.circle"
    }
  }

  package static func sentence(_ entry: TicketTitlesModel.Entry) -> String {
    let id = entry.ticket.shortID
    switch entry.state {
    case .waiting, .reading:
      return String(
        localized: "Reading the title of \(id)…", bundle: .module,
        comment: "A ticket's identifier: “acme/app#42”, “PROJ-123”.")
    case .signInRequired(let host):
      return String(
        localized: "Sign in to \(host) in the web view to read the title of \(id).",
        bundle: .module, comment: "A site, then a ticket's identifier.")
    case .inserted, .alreadyInNotes:
      return String(
        localized: "The title of \(id) is in the notes.", bundle: .module,
        comment: "A ticket's identifier.")
    case .notFound:
      return String(
        localized: "\(id) was not found, or is visible only once signed in: sign in in its tab.",
        bundle: .module, comment: "A ticket's identifier.")
    case .failed(let failure):
      return failed(failure, id: id)
    case .notesUnreadable:
      return String(
        localized: "The title of \(id) was not added: the notes could not be read.",
        bundle: .module, comment: "A ticket's identifier.")
    case .interrupted:
      return String(
        localized: "The title of \(id) was not read: its tab was closed.", bundle: .module,
        comment: "A ticket's identifier.")
    }
  }

  package static func failed(_ failure: TicketPageFailure, id: String) -> String {
    switch failure {
    case .http(let status):
      return String(
        localized: "The page of \(id) answered with the error \(String(status)).",
        bundle: .module, comment: "A ticket's identifier, then an HTTP status: “500”.")
    case .offline where !UsagePresentation.isMac:
      return String(
        localized: "The title of \(id) was not read: the computer is offline.", bundle: .module,
        comment: "A ticket's identifier.")
    case .offline:
      return String(
        localized: "The title of \(id) was not read: the Mac is offline.", bundle: .module,
        comment: "A ticket's identifier.")
    case .unreachable(let host):
      return String(
        localized: "The title of \(id) was not read: \(host) cannot be reached.",
        bundle: .module, comment: "A ticket's identifier, then a site.")
    case .untrustedCertificate(let host):
      return String(
        localized: "The title of \(id) was not read: the certificate of \(host) is not trusted.",
        bundle: .module, comment: "A ticket's identifier, then a site.")
    case .load(let reason):
      return String(
        localized: "The title of \(id) was not read: \(reason)", bundle: .module,
        comment: "A ticket's identifier, then the reason WebKit gave.")
    case .noTitle:
      return String(
        localized: "The page of \(id) gave no title.", bundle: .module,
        comment: "A ticket's identifier.")
    case .timedOut:
      return String(
        localized: "The page of \(id) did not load in time.", bundle: .module,
        comment: "A ticket's identifier.")
    }
  }
}
