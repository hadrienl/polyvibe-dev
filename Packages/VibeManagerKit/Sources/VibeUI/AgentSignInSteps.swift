import SwiftUI
import VibeApplication

/// Signs an agent's CLI in, in the browser.
struct AgentSignInButton: View {
  let model: AppModel
  let agent: AgentProviderID

  var body: some View {
    Button {
      model.signIn(agent: agent)
    } label: {
      Text("Sign In", bundle: .module)
    }
    .buttonStyle(.borderedProminent)
  }
}

/// Where an agent's sign-in stands, and what the user can do about it: on its page of the settings,
/// its rows those of the form, and under its account's quota (#678).
struct AgentSignInSteps: View {
  let model: AppModel
  let agent: AgentProviderID
  let name: String
  let progress: AgentSignInProgress
  /// Where the buttons stand: at the end of a row of the settings.
  var buttonAlignment: Alignment = .trailing

  var body: some View {
    switch progress {
    case .running:
      HStack {
        ProgressView().controlSize(.small)
        Text(
          "Signing in to \(name) in the browser…", bundle: .module,
          comment: "An agent's name.")
        Spacer()
        Button {
          model.cancelSignIn(agent: agent)
        } label: {
          Text("Cancel", bundle: .module)
        }
      }
    case .otherAccount(let expected, let actual, let detail, _, _):
      Text(
        "\(name) is now signed in to \(AgentSignInProgress.label(of: actual)), not \(expected.label).",
        bundle: .module, comment: "An agent's name, then two email addresses.")
      if let detail { Text(verbatim: detail).foregroundStyle(.secondary) }
      buttons {
        signInAgain
        Button {
          model.keepSignedInAccount(of: agent)
        } label: {
          Text("Keep This Account", bundle: .module)
        }
      }
    case .sameAccount(let other):
      Text(
        "\(name) is signed in to the same account as \(other).", bundle: .module,
        comment: "Two agents' names: an extra account of Claude Code or Codex, and another.")
      buttons { signInAgain }
    case .failed(let detail, _):
      if let detail { Text(verbatim: detail).foregroundStyle(.secondary) }
      buttons { AgentSignInButton(model: model, agent: agent) }
    }
  }

  private var signInAgain: some View {
    Button {
      model.signIn(agent: agent)
    } label: {
      Text("Sign In Again", bundle: .module)
    }
  }

  private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
    HStack { content() }
      .frame(maxWidth: .infinity, alignment: buttonAlignment)
  }
}
