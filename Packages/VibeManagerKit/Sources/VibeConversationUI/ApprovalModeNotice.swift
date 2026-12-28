import SwiftUI
import VibePresentation

/// Over the composer or the terminal: the session is still in Auto, which is no longer the mode
/// chosen for its agent (#915). Restart applies the choice, its conversation resumed.
public struct ApprovalModeNotice: View {
  private let notice: ConversationApprovalNotice
  private let font: Font
  private let restart: () -> Void
  private let close: () -> Void

  public init(
    notice: ConversationApprovalNotice, font: Font = .callout, restart: @escaping () -> Void,
    close: @escaping () -> Void
  ) {
    self.notice = notice
    self.font = font
    self.restart = restart
    self.close = close
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Label {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: notice.title)
          if let detail = notice.pendingDetail {
            Text(verbatim: detail).foregroundStyle(.secondary)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "exclamationmark.shield")
      }
      .font(font)
      Spacer()
      if notice.canRestart, !notice.isPending {
        Button(action: restart) {
          Text("Restart", bundle: .module)
        }
      }
      Button(action: close) {
        Text("Close", bundle: .module)
      }
    }
  }
}
