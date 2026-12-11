import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import VibeApplication

/// Shows the export exactly as it will be written, and saves it.
struct DiagnosticsExportSheet: View {
  let model: DiagnosticsExportModel
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Export Diagnostics", bundle: .module)
        .font(.title2.weight(.semibold))
      Text(
        """
        This is everything the file will contain. Read it, search it with ⌘F, then save it and \
        attach it to a report yourself: nothing is sent.
        """,
        bundle: .module
      )
      .fixedSize(horizontal: false, vertical: true)
      // `DiagnosticArchive.exclusions`, which the archive itself carries in English.
      Text(
        "Not included: what the terminals showed, prompts, notes, and the names of sessions and folders.",
        bundle: .module
      )
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)

      Group {
        switch model.state {
        case .collecting:
          ProgressView {
            Text("Gathering diagnostics…", bundle: .module)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready, .saved, .failed:
          ReadOnlyTextView(text: model.preview)
            .accessibilityLabel(Text("Diagnostics preview", bundle: .module))
            .accessibilityIdentifier("diagnostics-preview")
        }
      }
      .frame(minHeight: 320)
      .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))

      HStack {
        switch model.state {
        case .saved(let fileName):
          Label {
            Text("Saved as \(fileName).", bundle: .module, comment: "The name of the saved file.")
          } icon: {
            Image(systemName: "checkmark.circle.fill")
          }
          .foregroundStyle(.green)
        case .failed(let message):
          Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
        case .ready:
          Text(
            String(
              localized: "\(model.files.count) files", bundle: .module,
              comment: "How many files the diagnostics archive holds.")
              + ", "
              + ByteCountFormatter.string(
                fromByteCount: Int64(model.totalBytes), countStyle: .file)
          )
          .foregroundStyle(.secondary)
        case .collecting:
          EmptyView()
        }
        Spacer()
        Button(action: close) {
          if isSaved {
            Text("Done", bundle: .module)
          } else {
            Text("Cancel", bundle: .module)
          }
        }
        .keyboardShortcut(.cancelAction)
        Button(action: save) {
          Text("Save…", bundle: .module)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(model.state == .collecting)
        .accessibilityIdentifier("diagnostics-save")
      }
    }
    .padding(20)
    .frame(minWidth: 640, idealWidth: 760, minHeight: 520, idealHeight: 620)
  }

  private var isSaved: Bool {
    if case .saved = model.state { return true }
    return false
  }

  private func save() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = model.suggestedFileName
    panel.allowedContentTypes = [.zip]
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    model.save(to: url)
  }
}

/// A text the user can scroll, select, copy and search, and not change.
struct ReadOnlyTextView: NSViewRepresentable {
  let text: String

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSTextView.scrollableTextView()
    guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
    textView.isEditable = false
    textView.isSelectable = true
    textView.usesFindBar = true
    textView.isIncrementalSearchingEnabled = true
    textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    textView.textContainerInset = NSSize(width: 6, height: 6)
    textView.string = text
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let textView = scrollView.documentView as? NSTextView, textView.string != text else {
      return
    }
    textView.string = text
  }
}
