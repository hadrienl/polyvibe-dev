import Foundation

extension UsagePresentation {
  package static var costTitle: LocalizedStringResource {
    LocalizedStringResource(
      "Cost", bundle: .module, comment: "A session's usage: what it cost.")
  }

  package static var tokensTitle: LocalizedStringResource {
    LocalizedStringResource(
      "Tokens", bundle: .module, comment: "A session's usage: the tokens its agent reported.")
  }
}
