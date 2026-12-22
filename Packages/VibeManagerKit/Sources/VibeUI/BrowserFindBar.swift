import AppKit
import SwiftUI
import VibeBrowser
import VibeDomain

/// The search in the page (#806), between the address bar and the page: ⌘F opens it, Return and ⌘G
/// go to the next match, ⇧Return and ⇧⌘G to the previous one, Escape closes it.
struct BrowserFindBar: View {
  let model: AppModel
  let sessionID: SessionID
  let find: BrowserPageFind
  @FocusState private var isFocused: Bool

  var body: some View {
    HStack(spacing: 2) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        TextField(text: text, prompt: Text("Find in Page", bundle: .module)) {
          Text("Find in Page", bundle: .module)
        }
        .textFieldStyle(.plain)
        .focused($isFocused)
        .onSubmit {
          let backwards = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
          Task { if backwards { await find.previous() } else { await find.next() } }
        }
        .onExitCommand { model.closeFindInPage() }
        .accessibilityIdentifier("web-find-field")
        if find.isNotFound {
          Text("Not found", bundle: .module)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize()
        }
      }
      .padding(.horizontal, 8)
      .frame(height: 26)
      .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
      .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)))
      .padding(.horizontal, 4)

      Button {
        Task { await find.previous() }
      } label: {
        Image(systemName: "chevron.up").frame(width: 26, height: 24)
      }
      .disabled(find.text.isEmpty)
      .instantTooltip(Text("Previous Match", bundle: .module))
      .accessibilityLabel(Text("Previous Match", bundle: .module))

      Button {
        Task { await find.next() }
      } label: {
        Image(systemName: "chevron.down").frame(width: 26, height: 24)
      }
      .disabled(find.text.isEmpty)
      .instantTooltip(Text("Next Match", bundle: .module))
      .accessibilityLabel(Text("Next Match", bundle: .module))

      Button {
        model.closeFindInPage()
      } label: {
        Image(systemName: "xmark").frame(width: 26, height: 24)
      }
      .instantTooltip(Text("Close Find Bar", bundle: .module))
      .accessibilityLabel(Text("Close Find Bar", bundle: .module))
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 6)
    .frame(height: 34)
    .onAppear { takeKeyboard() }
    .onChange(of: model.isFindFocusPending) { takeKeyboard() }
    .onChange(of: isFocused) { _, focused in model.isFindFieldFocused = focused }
    .onChange(of: find.isNotFound) { _, isNotFound in
      guard isNotFound else { return }
      AccessibilityNotification.Announcement(String(localized: "Not found", bundle: .module))
        .post()
    }
    .onDisappear { model.findBarDidDisappear(from: sessionID) }
  }

  /// Written by the field only: another tab's text, shown when it comes forward, searches nothing.
  private var text: Binding<String> {
    Binding(
      get: { find.text },
      set: { find.search($0) })
  }

  private func takeKeyboard() {
    guard model.isFindFocusPending else { return }
    model.isFindFocusPending = false
    if isFocused {
      // ⌘F again: what is typed next replaces the text.
      NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
    } else {
      isFocused = true
    }
  }
}
