import Foundation
import VibeApplication
import VibeMarkdown
import VibePresentation

/// Tools and sub-agents, as `ToolBlockView` and `SubagentViews` show them on the Mac: a title a
/// click folds or unfolds, then what the call was asked, the files it changed and what it printed.
extension ConversationTextBuilder {
  // MARK: - Tools

  func toolBlock(_ block: ConversationBlock, indent: Int) -> [ConversationParagraph] {
    let isExpanded = self.isExpanded(block)
    var paragraphs = [toolHeader(block, isExpanded: isExpanded, indent: indent)]
    guard isExpanded, case .entry(let entry) = block, let call = entry.toolCall else {
      return paragraphs
    }
    paragraphs += details(of: call, indent: indent + 1)
    return paragraphs
  }

  func toolGroup(_ block: ConversationBlock, entries: [ConversationEntry], indent: Int)
    -> [ConversationParagraph]
  {
    let isExpanded = self.isExpanded(block)
    var paragraphs = [toolHeader(block, isExpanded: isExpanded, indent: indent)]
    guard isExpanded else { return paragraphs }
    for entry in entries {
      paragraphs += toolBlock(.entry(entry), indent: indent + 1)
    }
    return paragraphs
  }

  /// The block's title: what it did, to what, how it ended.
  private func toolHeader(_ block: ConversationBlock, isExpanded: Bool, indent: Int)
    -> ConversationParagraph
  {
    let calls = block.calls
    let title: ToolCallTitle
    switch block {
    case .entry(let entry):
      title =
        entry.toolCall.map { ToolCallSummary.title(for: $0) }
        ?? ToolCallTitle(symbolName: "", title: "")
    case .toolGroup(_, let entries), .subagentGroup(_, let entries):
      title = ToolCallSummary.title(forGroup: entries.compactMap(\.toolCall))
    }
    let state = block.toolState ?? .succeeded
    let fold = ConversationTextAction.fold(
      ConversationFold(.toggle(block.id), expands: !isExpanded))
    var spans = [
      ConversationSpan(
        Self.chevron(isExpanded), style: ConversationSpanStyle(color: .secondary), action: fold),
      ConversationSpan(title.title, style: ConversationSpanStyle(isBold: true), action: fold),
    ]
    let edits = calls.filter { $0.kind == .edit || $0.kind == .create }
    if !edits.isEmpty, edits.count == calls.count {
      let added = edits.reduce(0) { $0 + ($1.facts.addedLines ?? 0) }
      let removed = edits.reduce(0) { $0 + ($1.facts.removedLines ?? 0) }
      if added + removed > 0 {
        // The spaces are the title's: the code's font has wide ones.
        spans.append(ConversationSpan("  "))
        spans.append(
          ConversationSpan(
            "+\(added)", style: ConversationSpanStyle(isMonospaced: true, color: .added)))
        spans.append(ConversationSpan(" "))
        spans.append(
          ConversationSpan(
            "−\(removed)", style: ConversationSpanStyle(isMonospaced: true, color: .removed)))
      }
    }
    var outcomeRole = Self.role(for: state)
    if calls.contains(where: { ($0.facts.tests?.failed ?? 0) > 0 }) { outcomeRole = .failure }
    if let outcome = title.outcome {
      spans.append(
        ConversationSpan(
          "  " + outcome, style: ConversationSpanStyle(isBold: true, color: outcomeRole)))
    }
    if let detail = title.detail, !detail.isEmpty {
      spans.append(ConversationSpan("  " + detail, style: ConversationSpanStyle(color: .secondary)))
    }
    // Said once: not again after an outcome that already says it.
    let word = Self.label(for: state)
    if state != .succeeded, title.outcome?.localizedCaseInsensitiveContains(word) != true {
      spans.append(
        ConversationSpan(" · " + word, style: ConversationSpanStyle(color: Self.role(for: state))))
    }
    if state == .succeeded {
      spans.append(ConversationSpan(Self.success, style: ConversationSpanStyle(color: .success)))
    }
    let background: ConversationParagraphStyle.Background =
      state == .awaitingPermission ? .warning : .surface
    return ConversationParagraph(
      style: ConversationParagraphStyle(indent: indent, background: background, spaceAbove: 2),
      spans: spans,
      kind: .title(
        ConversationTitle(
          symbolName: title.symbolName, state: state, isExpanded: isExpanded,
          prefix: Self.chevron(isExpanded), suffix: state == .succeeded ? Self.success : "")))
  }

  /// What a call was asked, the files it changed and what it printed (`ToolCallDetails`).
  func details(of call: ToolCall, indent: Int) -> [ConversationParagraph] {
    var paragraphs: [ConversationParagraph] = []
    switch call.kind {
    case .todo:
      for parameter in call.parameters where parameter.key == .todo {
        let parts = parameter.value.split(separator: "\t", maxSplits: 1).map(String.init)
        let status = parts.first ?? ""
        let text = parts.count > 1 ? parts[1] : ""
        let isDone = status == "completed"
        let mark = isDone ? "✓ " : status == "in_progress" ? "◐ " : "○ "
        paragraphs.append(
          ConversationParagraph(
            style: ConversationParagraphStyle(indent: indent),
            spans: [
              ConversationSpan(
                mark, style: ConversationSpanStyle(color: isDone ? .success : .secondary)),
              ConversationSpan(
                text,
                style: ConversationSpanStyle(
                  isStrikethrough: isDone, color: isDone ? .secondary : .text)),
            ], kind: .item))
      }
    case .plan:
      if let plan = call.parameter(.plan) {
        paragraphs += MarkdownText(indent: indent).paragraphs(markdown(plan))
      }
    case .image:
      // Read once it is whole.
      if call.state == .succeeded { paragraphs.append(producedImage(of: call, indent: indent)) }
      paragraphs += parameters(of: call, indent: indent)
    default:
      paragraphs += parameters(of: call, indent: indent)
    }
    for change in call.changes {
      paragraphs += diff(change, indent: indent)
    }
    if let output = call.output, !output.text.isEmpty, call.kind != .todo {
      paragraphs += self.output(output, indent: indent)
    }
    return paragraphs
  }

  /// The image a call made, as `ProducedImageView` shows it: a file that exists, of an image's type.
  private func producedImage(of call: ToolCall, indent: Int) -> ConversationParagraph {
    // Looked for on another computer, the user's name and password would be sent to it.
    guard !ConversationPictures.isOnNetwork(call.parameter(.path) ?? ""),
      let file = call.producedImage
    else {
      return ConversationParagraph(
        style: ConversationParagraphStyle(indent: indent),
        spans: [
          ConversationSpan(
            String(
              localized: "The image is no longer where the agent saved it.", bundle: .module),
            style: ConversationSpanStyle(color: .secondary))
        ], kind: .line)
    }
    var line = ConversationParagraph(
      style: ConversationParagraphStyle(indent: indent),
      spans: [
        ConversationSpan(
          "📎 " + file.lastPathComponent, style: ConversationSpanStyle(color: .accent),
          action: .reveal(file.path))
      ], kind: .attachment)
    line.attachment = MessageAttachment(
      id: call.callID, kind: .image, source: .file(file), name: file.lastPathComponent)
    return line
  }

  private func parameters(of call: ToolCall, indent: Int) -> [ConversationParagraph] {
    // The path of an edit is the header of its diff already.
    let shown = call.parameters.filter {
      ![ToolParameter.Key.todo, .plan].contains($0.key)
        && !($0.key == .path && !call.changes.isEmpty)
    }
    return shown.map { parameter in
      var value = ConversationSpan(
        parameter.value, style: ConversationSpanStyle(isMonospaced: true, color: .text))
      if parameter.key == .url, let url = MarkdownDocument.safeLink(parameter.value) {
        // The address a tool fetched, opened as any link of the conversation (#186).
        value.style.color = .accent
        value.style.isUnderlined = true
        value.action = .open(url)
      } else if parameter.key == .path, call.kind == .image {
        value.style.color = .accent
        value.action = .reveal(parameter.value)
      }
      // A value of several lines stays one paragraph: its lines are joined as the Mac's grid
      // shows them, wrapped.
      value.text = value.text.replacingOccurrences(of: "\n", with: " ⏎ ")
      return ConversationParagraph(
        style: ConversationParagraphStyle(indent: indent),
        spans: [
          ConversationSpan(
            Self.name(of: parameter.key) + "  ",
            style: ConversationSpanStyle(isBold: true, color: .secondary)),
          value,
        ], kind: .line)
    }
  }

  /// A file's diff: its path, then each hunk, a line per paragraph with its numbers in a gutter,
  /// added lines on green, removed ones on red (`DiffView`).
  func diff(_ change: FileDiff, indent: Int) -> [ConversationParagraph] {
    var paragraphs = [
      ConversationParagraph(
        style: ConversationParagraphStyle(indent: indent, spaceAbove: 4),
        spans: [
          ConversationSpan(
            change.path,
            style: ConversationSpanStyle(isBold: true, isMonospaced: true, color: .accent),
            action: .reveal(change.path)),
          ConversationSpan(
            "  +\(change.addedLineCount)",
            style: ConversationSpanStyle(isMonospaced: true, color: .added)),
          ConversationSpan(
            " −\(change.removedLineCount)",
            style: ConversationSpanStyle(isMonospaced: true, color: .removed)),
        ], kind: .line)
    ]
    let numbers = change.hunks.flatMap(\.lines).flatMap { [$0.oldNumber, $0.newNumber] }
    let width = String(numbers.compactMap { $0 }.max() ?? 0).count
    func gutter(_ number: Int?) -> String {
      let text = number.map(String.init) ?? ""
      return String(repeating: " ", count: max(width - text.count, 0)) + text
    }
    for (index, hunk) in change.hunks.enumerated() {
      if index > 0 {
        paragraphs.append(
          ConversationParagraph(
            style: ConversationParagraphStyle(indent: indent, background: .code),
            spans: [
              ConversationSpan(
                "⋯", style: ConversationSpanStyle(isMonospaced: true, color: .secondary))
            ]))
      }
      for line in hunk.lines {
        let look = Self.look(of: line.kind)
        let (mark, role, background) = (look.mark, look.role, look.background)
        paragraphs.append(
          ConversationParagraph(
            style: ConversationParagraphStyle(indent: indent, background: background),
            spans: [
              ConversationSpan(
                gutter(line.oldNumber) + " " + gutter(line.newNumber) + " ",
                style: ConversationSpanStyle(isMonospaced: true, color: .secondary)),
              ConversationSpan(
                mark + " " + line.text,
                style: ConversationSpanStyle(isMonospaced: true, color: role)),
            ]))
      }
    }
    if change.omittedLineCount > 0 {
      paragraphs.append(
        ConversationParagraph(
          style: ConversationParagraphStyle(indent: indent),
          spans: [
            ConversationSpan(
              String(localized: "\(change.omittedLineCount) more lines not shown", bundle: .module),
              style: ConversationSpanStyle(color: .secondary, scale: 0.9))
          ]))
    }
    return paragraphs
  }

  private static func look(of kind: DiffLine.Kind) -> (
    mark: String, role: ConversationTextRole, background: ConversationParagraphStyle.Background
  ) {
    switch kind {
    case .added: return ("+", .added, .added)
    case .removed: return ("−", .removed, .removed)
    case .context: return (" ", .codeText, .code)
    }
  }

  static func name(of key: ToolParameter.Key) -> String {
    switch key {
    case .command: return String(localized: "Command", bundle: .module)
    case .path: return String(localized: "Path", bundle: .module)
    case .pattern: return String(localized: "Pattern", bundle: .module)
    case .query: return String(localized: "Query", bundle: .module)
    case .url: return String(localized: "URL", bundle: .module)
    case .server: return String(localized: "Server", bundle: .module)
    case .tool: return String(localized: "Tool", bundle: .module)
    case .arguments: return String(localized: "Arguments", bundle: .module)
    case .description: return String(localized: "Description", bundle: .module)
    case .prompt: return String(localized: "Prompt", bundle: .module)
    case .workingDirectory: return String(localized: "Folder", bundle: .module)
    case .lines: return String(localized: "Lines", bundle: .module)
    case .plan: return String(localized: "Plan", bundle: .module)
    case .answer: return String(localized: "Answer", bundle: .module)
    case .multipleChoices: return String(localized: "Several Choices", bundle: .module)
    case .question: return String(localized: "Question", bundle: .module)
    case .preview: return String(localized: "Preview", bundle: .module)
    case .todo: return String(localized: "Task", bundle: .module)
    }
  }

  // MARK: - Sub-agents

  /// A sub-agent's block (`SubagentBlockView`): what it was asked to do, its state and its
  /// figures; unfolded, its mission, its activity and its answer.
  func subagent(_ call: ToolCall, indent: Int) -> [ConversationParagraph] {
    let run = call.subagent ?? SubagentRun()
    let isExpanded = isSubagentExpanded(call)
    let fold = ConversationTextAction.fold(
      ConversationFold(.subagent(callID: call.callID), expands: !isExpanded))
    var spans = [
      ConversationSpan(
        Self.chevron(isExpanded), style: ConversationSpanStyle(color: .secondary), action: fold),
      ConversationSpan(
        Self.description(of: call), style: ConversationSpanStyle(isBold: true), action: fold),
    ]
    if let type = run.type {
      spans.append(ConversationSpan("  " + type, style: ConversationSpanStyle(color: .accent)))
    }
    if let outcome = Self.outcome(of: call) {
      spans.append(
        ConversationSpan(
          "  " + outcome,
          style: ConversationSpanStyle(isBold: true, color: Self.role(for: call.state))))
    } else if !call.state.isFinished {
      spans.append(
        ConversationSpan(
          "  " + Self.label(for: call.state), style: ConversationSpanStyle(color: .secondary)))
    }
    let figures = Self.figures(of: call)
    if !figures.isEmpty {
      spans.append(
        ConversationSpan("  " + figures, style: ConversationSpanStyle(color: .secondary)))
    }
    if call.state == .succeeded {
      spans.append(ConversationSpan(Self.success, style: ConversationSpanStyle(color: .success)))
    }
    var paragraphs = [
      ConversationParagraph(
        style: ConversationParagraphStyle(
          indent: indent, background: call.state == .awaitingPermission ? .warning : .surface,
          spaceAbove: 2),
        spans: spans,
        kind: .title(
          ConversationTitle(
            symbolName: "person.2", state: call.state, isExpanded: isExpanded,
            prefix: Self.chevron(isExpanded),
            suffix: call.state == .succeeded ? Self.success : "")))
    ]
    guard isExpanded else { return paragraphs }
    paragraphs += sections(of: call, run: run, indent: indent + 1)
    return paragraphs
  }

  func subagentGroup(_ block: ConversationBlock, runs: [ConversationEntry], indent: Int)
    -> [ConversationParagraph]
  {
    let isExpanded = self.isExpanded(block)
    let calls = runs.compactMap(\.toolCall)
    let fold = ConversationTextAction.fold(
      ConversationFold(.toggle(block.id), expands: !isExpanded))
    let done = calls.filter { $0.state.isFinished }.count
    var paragraphs = [
      ConversationParagraph(
        style: ConversationParagraphStyle(indent: indent, background: .surface, spaceAbove: 2),
        spans: [
          ConversationSpan(
            Self.chevron(isExpanded), style: ConversationSpanStyle(color: .secondary), action: fold),
          ConversationSpan(
            String(localized: "\(calls.count) sub-agents", bundle: .module),
            style: ConversationSpanStyle(isBold: true), action: fold),
          ConversationSpan(
            "  " + String(localized: "\(done) done", bundle: .module),
            style: ConversationSpanStyle(color: .secondary)),
        ],
        kind: .title(
          ConversationTitle(
            symbolName: "person.2", state: block.toolState, isExpanded: isExpanded,
            prefix: Self.chevron(isExpanded))))
    ]
    guard isExpanded else { return paragraphs }
    for call in calls {
      paragraphs += subagent(call, indent: indent + 1)
    }
    return paragraphs
  }

  /// Its mission, its activity and its answer (`SubagentSections`).
  private func sections(of call: ToolCall, run: SubagentRun, indent: Int)
    -> [ConversationParagraph]
  {
    var paragraphs: [ConversationParagraph] = []
    if let prompt = call.parameter(.prompt), !prompt.isEmpty {
      let id = ConversationModel.missionToggleID(call.callID)
      let isOpen = isToggled(id, false)
      paragraphs.append(
        section(
          String(localized: "Mission", bundle: .module),
          preview: isOpen ? nil : Self.firstLine(of: prompt), isOpen: isOpen,
          action: .fold(ConversationFold(.toggle(id), expands: !isOpen)), indent: indent))
      if isOpen { paragraphs += MarkdownText(indent: indent + 1).paragraphs(markdown(prompt)) }
    } else {
      paragraphs.append(
        note(
          String(localized: "Mission", bundle: .module),
          String(localized: "Not given by the agent", bundle: .module), indent: indent))
    }
    if run.depth > SubagentRun.maximumShownDepth {
      paragraphs.append(
        note(
          String(localized: "Activity", bundle: .module),
          String(localized: "Not shown at this depth", bundle: .module), indent: indent))
    } else {
      let isOpen = isToggled(ConversationModel.activityToggleID(call.callID), false)
      paragraphs.append(
        section(
          String(localized: "Activity", bundle: .module), preview: Self.activitySummary(of: call),
          isOpen: isOpen,
          action: .fold(ConversationFold(.subagentActivity(callID: call.callID), expands: !isOpen)),
          indent: indent))
      if isOpen {
        if let entries = run.activityEntries {
          for block in ConversationGrouping.blocks(entries) {
            paragraphs += self.paragraphs(block, indent: indent + 1)
          }
        } else if run.activity == .loading {
          paragraphs.append(
            note(nil, String(localized: "Reading its answer…", bundle: .module), indent: indent + 1)
          )
        }
      }
    }
    if let failure = run.failure, !failure.isEmpty {
      paragraphs.append(
        ConversationParagraph(
          style: ConversationParagraphStyle(indent: indent),
          spans: [ConversationSpan(failure, style: ConversationSpanStyle(color: .failure))]))
    }
    if let result = run.result, !result.isEmpty {
      let id = ConversationModel.resultToggleID(call.callID)
      let isOpen = isToggled(id, true)
      paragraphs.append(
        section(
          String(localized: "Result", bundle: .module), preview: nil, isOpen: isOpen,
          action: .fold(ConversationFold(.toggle(id), expands: !isOpen)), indent: indent))
      if isOpen { paragraphs += MarkdownText(indent: indent + 1).paragraphs(markdown(result)) }
    } else if call.state == .succeeded, run.activity == .notFound {
      paragraphs.append(
        note(nil, String(localized: "Its answer was not found", bundle: .module), indent: indent))
    } else if call.state == .succeeded, run.activity == .loading {
      paragraphs.append(
        note(nil, String(localized: "Reading its answer…", bundle: .module), indent: indent))
    }
    return paragraphs
  }

  private func section(
    _ title: String, preview: String?, isOpen: Bool, action: ConversationTextAction, indent: Int
  ) -> ConversationParagraph {
    var spans = [
      ConversationSpan(
        Self.chevron(isOpen) + title, style: ConversationSpanStyle(isBold: true), action: action)
    ]
    if let preview, !preview.isEmpty {
      spans.append(
        ConversationSpan("  " + preview, style: ConversationSpanStyle(color: .secondary)))
    }
    return ConversationParagraph(
      style: ConversationParagraphStyle(indent: indent), spans: spans,
      kind: .title(ConversationTitle(isExpanded: isOpen, prefix: Self.chevron(isOpen))))
  }

  private func note(_ title: String?, _ text: String, indent: Int) -> ConversationParagraph {
    var spans: [ConversationSpan] = []
    if let title {
      spans.append(ConversationSpan(title + "  ", style: ConversationSpanStyle(isBold: true)))
    }
    spans.append(
      ConversationSpan(text, style: ConversationSpanStyle(isItalic: true, color: .secondary)))
    return ConversationParagraph(
      style: ConversationParagraphStyle(indent: indent), spans: spans, kind: .line)
  }

  static func firstLine(of text: String) -> String {
    let line =
      text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).first.map(
        String.init) ?? ""
    return line.trimmingCharacters(in: .whitespaces)
  }

  static func description(of call: ToolCall) -> String {
    call.parameter(.description) ?? call.summary ?? call.subagent?.type
      ?? String(localized: "Sub-agent", bundle: .module)
  }

  static func outcome(of call: ToolCall) -> String? {
    switch call.state {
    case .failed: return String(localized: "failed", bundle: .module)
    case .awaitingPermission:
      return String(localized: "waiting for your permission", bundle: .module)
    case .interrupted:
      return call.subagent?.result == nil
        ? String(localized: "interrupted without an answer", bundle: .module)
        : String(localized: "interrupted", bundle: .module)
    case .refused: return String(localized: "not allowed", bundle: .module)
    default: return nil
    }
  }

  /// « in the background · 14 tools » while it runs, « 9 tools » once done; durations are the
  /// Mac's alone for now.
  static func figures(of call: ToolCall) -> String {
    let run = call.subagent ?? SubagentRun()
    var parts: [String] = []
    if !call.state.isFinished, run.mode == .background {
      parts.append(String(localized: "in the background", bundle: .module))
    }
    if run.taskCount > 1 {
      parts.append(String(localized: "\(run.taskCount) tasks", bundle: .module))
    }
    let tools =
      (call.state.isFinished ? run.usage?.toolUses : nil)
      ?? run.activityEntries.map { SubagentActivitySummary(entries: $0).toolCount }
    if let tools {
      parts.append(String(localized: "\(tools) tools", bundle: .module))
    }
    return parts.joined(separator: " · ")
  }

  static func activitySummary(of call: ToolCall) -> String? {
    let run = call.subagent ?? SubagentRun()
    if let entries = run.activityEntries {
      let summary = SubagentActivitySummary(entries: entries)
      var parts = [String(localized: "\(summary.toolCount) tools", bundle: .module)]
      if summary.editedFileCount > 0 {
        parts.append(String(localized: "\(summary.editedFileCount) files edited", bundle: .module))
      }
      return parts.joined(separator: " · ")
    }
    return run.usage?.toolUses.map { String(localized: "\($0) tools", bundle: .module) }
  }
}
