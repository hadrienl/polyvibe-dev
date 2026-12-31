import Foundation
import Observation
import VibeApplication
import VibeMarkdown
import VibePresentation

/// The native text view a conversation is written into, on Windows or Linux (#495).
@MainActor
public protocol ConversationTextView: AnyObject {
  /// Replaces the blocks `change.range` of those it shows with `change.blocks`. At `.end`, a view
  /// at its end stays there; at `.start`, the text in front of the reader stays where it is.
  func apply(_ change: ConversationTextChange)
}

/// Follows a session's conversation and writes its last blocks into a text view (#495).
///
/// The page: the last `pageSize` blocks when the conversation is shown, a step more each time the
/// reader asks for earlier ones (scrolled to the top, or a click on the line over the page). Its
/// first block stays the same while blocks arrive at the end, so that nothing moves under the
/// reader: a long conversation opens on what was said last, without writing every block it holds
/// — 2,000 messages and more are read by the model, a page of them is written into the view.
///
/// The overview brings up any part of the conversation (#903): the page is then the blocks around
/// it, and ends on a line for those after them, until it reaches the end again.
///
/// It follows the model through Swift's Observation, as `ModelMirror` does for SwiftCrossUI's
/// views, but writes into the view itself: SwiftCrossUI never lays the conversation out.
@MainActor
public final class ConversationReader {
  public static let defaultPageSize = 60

  public weak var view: (any ConversationTextView)?
  public private(set) var model: ConversationModel?
  /// The blocks written into the view now.
  public private(set) var shown: [ConversationTextBlock] = []
  /// The index, in the model's blocks, of the first one shown.
  public private(set) var firstShown = 0
  /// One past the last one shown, while the page stops before the end of the conversation; `nil`
  /// when it goes to its end, and follows it.
  public private(set) var endShown: Int?
  public let pageSize: Int
  /// Opens an address in the default browser.
  public var openURL: (URL) -> Void = { _ in }
  /// Shows a file in the file manager: an absolute path, checked by `ConversationFileLink`.
  public var reveal: (String) -> Void = { _ in }
  /// The session's folder, in which a relative file link is resolved.
  public private(set) var workingDirectory: String?
  /// Runs around each change written into the view: the detailed log's steps (#905).
  public var aroundApply: (@MainActor (() -> Void) -> Void)?
  /// Called once a change is written: the measures of the interface proof.
  public var onApply: ((ConversationTextChange, _ total: Int) -> Void)?
  /// Called once another conversation is shown, its page written.
  public var onShow: (() -> Void)?

  private var tracking = 0
  /// The first block of the page, by its identifier.
  private var firstID: String?
  /// The page starts at the end of what is read until the first reading is done: the transcript
  /// arrives in pieces while it is read.
  private var isAnchoredAtEnd = true
  private var cache:
    [String: (
      block: ConversationBlock, context: Context, day: String?, text: ConversationTextBlock
    )] = [:]

  /// What, besides a block, decides how it is written: the folds clicked, the settings that
  /// unfold failures and edits, the request answered under a call.
  private struct Context: Equatable {
    var toggleRevision: Int
    var appearance: ConversationAppearance
    var request: ConversationRequest?
    /// The answer read aloud now, which offers to stop.
    var reading: String?
    var hasVoice: Bool
    var offersAside: Bool
    /// The times are written in it.
    var timeZone: TimeZone
  }

  public init(pageSize: Int = ConversationReader.defaultPageSize) {
    self.pageSize = pageSize
  }

  /// Shows a conversation, or none: its last page, from its end. `workingDirectory`: the
  /// session's folder, for its relative file links.
  public func show(_ model: ConversationModel?, workingDirectory: String? = nil) {
    self.workingDirectory = workingDirectory
    guard model !== self.model else { return }
    self.model?.setShown(false)
    self.model = model
    model?.setShown(true)
    cache = [:]
    firstShown = 0
    endShown = nil
    isAnchoredAtEnd = true
    update(kind: .replaced)
    onShow?()
  }

  /// Shows a page of earlier blocks over those shown.
  public func showEarlier() {
    guard firstShown > 0 else { return }
    isAnchoredAtEnd = false
    firstShown = max(firstShown - pageSize, 0)
    update(kind: .start)
  }

  /// Shows a page of the blocks after those shown.
  public func showLater() {
    guard let end = endShown, let model else { return }
    let next = end + pageSize
    endShown = next < model.blocks.count ? next : nil
    update(kind: .later)
  }

  /// The blocks shown now, by their index in the model's.
  public var shownRange: Range<Int> {
    let count = model?.blocks.count ?? 0
    let first = min(firstShown, count)
    return first..<max(min(endShown ?? count, count), first)
  }

  /// Shows these blocks alone, wherever they are in the conversation: what the overview brings up.
  /// The view is not scrolled.
  public func show(blocks range: Range<Int>) {
    guard let model else { return }
    let range = range.clamped(to: 0..<model.blocks.count)
    guard !range.isEmpty else { return }
    isAnchoredAtEnd = false
    firstShown = range.lowerBound
    endShown = range.upperBound < model.blocks.count ? range.upperBound : nil
    update(kind: .jumped)
  }

  /// Back to the last page, when the page shown stops before it.
  public func showEnd() {
    guard endShown != nil, let model else { return }
    endShown = nil
    firstShown = max(model.blocks.count - pageSize, 0)
    update(kind: .jumped)
  }

  /// Opens an image in the system's viewer.
  public var viewPicture: (MessageAttachment) -> Void = { _ in }

  public func perform(_ action: ConversationTextAction) {
    switch action {
    case .open(let url):
      // A session's own address (#833) is the application's: never handed to the system.
      guard MarkdownDocument.safeLink(url.absoluteString) != nil,
        SessionLink.session(at: url) == nil
      else { return }
      // Opens outside: only web and mail addresses, checked just above by
      // `MarkdownDocument.safeLink`, the same rule as `LinkRouting` on the Mac (#245).
      openURL(url)
    case .reveal(let linked):
      // An agent wrote the link: only an absolute path, without what would end Explorer's
      // argument, is handed to the file manager.
      guard let path = ConversationFileLink.path(linked, in: workingDirectory) else { return }
      reveal(path)
    case .showEarlier: showEarlier()
    case .showLater: showLater()
    case .toggleBookmark(let id, let passage):
      guard let model, model.usesMoments, let block = model.blocks.first(where: { $0.id == id })
      else { return }
      model.toggleBookmark(block, unit: passage)
    case .fold(let fold): self.fold(fold)
    case .view(let attachment): viewPicture(attachment)
    case .readAloud(let id): toggleReading(id)
    case .aside(let id, let excerpt):
      guard let model, let block = model.blocks.first(where: { $0.id == id }),
        let said = ConversationTextBuilder.said(in: block)
      else { return }
      model.asideAction(author: said.author, date: said.date)?(excerpt ?? said.text)
    case .runCommand(let command):
      // Checked again as it leaves: one command, shown whole. The model holds it back while the
      // agent could not take it.
      guard let model, ShellCommandBlock.prompt(in: command) == command else { return }
      Task { await model.runShellCommand(command) }
    }
  }

  private func toggleReading(_ id: String) {
    guard let model, let readAloud = model.readAloud else { return }
    if readAloud.isReading(id) { return readAloud.stop() }
    guard let answer = model.agentAnswers.first(where: { $0.id == id }) else { return }
    readAloud.read(answer.text, id: id)
  }

  private func fold(_ fold: ConversationFold) {
    guard let model else { return }
    switch fold.target {
    case .toggle(let id):
      model.setExpanded(fold.expands, for: id)
    case .subagentActivity(let callID):
      model.setSubagentActivityExpanded(fold.expands, callID: callID)
    case .subagent(let callID):
      guard let call = Self.call(callID, in: model.blocks.flatMap(\.calls)) else { return }
      model.setSubagentExpanded(fold.expands, call: call)
    }
  }

  /// A call by its identifier, among `calls` and the sub-agents' calls inside them.
  private static func call(_ id: String, in calls: [ToolCall]) -> ToolCall? {
    for call in calls {
      if call.callID == id { return call }
      if let inner = call.subagent?.activityEntries,
        let found = Self.call(id, in: inner.compactMap(\.toolCall))
      {
        return found
      }
    }
    return nil
  }

  /// Writes what the model holds now into the view, and follows what it reads for the next
  /// change.
  private func update(kind: ConversationTextChange.Kind?) {
    tracking += 1
    let token = tracking
    let page = Observation.withObservationTracking {
      self.page(keepsPlace: kind == nil)
    } onChange: { [weak self] in
      // Called as the change begins: the model is read again once it is made.
      Task { @MainActor [weak self] in
        guard let self, self.tracking == token else { return }
        self.update(kind: nil)
      }
    }
    guard var change = ConversationTextChange.between(shown, page) else { return }
    if let kind {
      change = ConversationTextChange(range: change.range, blocks: change.blocks, kind: kind)
    } else if endShown != nil, change.kind == .end {
      // The end of the page is not that of the conversation: nobody follows it.
      change = ConversationTextChange(range: change.range, blocks: change.blocks, kind: .later)
    }
    shown = page
    if let aroundApply {
      aroundApply { view?.apply(change) }
    } else {
      view?.apply(change)
    }
    onApply?(change, model?.blocks.count ?? 0)
  }

  /// The page as it should be shown now.
  ///
  /// - Parameter keepsPlace: not when another place was just asked for.
  private func page(keepsPlace: Bool) -> [ConversationTextBlock] {
    guard let model else { return [] }
    let blocks = model.blocks
    switch model.snapshot.availability {
    case .loading where blocks.isEmpty:
      return [
        ConversationTextBuilder.status(
          String(localized: "Reading the conversation…", bundle: .module))
      ]
    case .notYetWritten(let name) where blocks.isEmpty:
      return [
        ConversationTextBuilder.status(
          String(localized: "\(name) has not written anything yet.", bundle: .module))
      ]
    case .unsupported, .noAgent:
      return [
        ConversationTextBuilder.status(
          String(localized: "This session has no readable conversation.", bundle: .module))
      ]
    default: break
    }
    if isAnchoredAtEnd {
      firstShown = max(blocks.count - pageSize, 0)
      if model.snapshot.availability != .loading { isAnchoredAtEnd = false }
    } else if firstShown > blocks.count {
      // A conversation read again from its start may hold fewer blocks than before.
      firstShown = max(blocks.count - pageSize, 0)
    }
    if keepsPlace { keepPlace(in: blocks) }
    if let end = endShown, end >= blocks.count || end <= firstShown { endShown = nil }
    // Read so that a fold, or a change of the settings that fold blocks, writes them again.
    let readAloud = model.readAloud
    let context = Context(
      toggleRevision: model.toggleRevision, appearance: model.appearance, request: model.request,
      reading: readAloud?.readingID, hasVoice: readAloud != nil, offersAside: model.offersAside,
      timeZone: model.clock.calendar.timeZone)
    let builder = ConversationTextBuilder(
      isExpanded: { model.isExpanded($0) },
      isToggled: { model.isExpanded(id: $0, default: $1) },
      isSubagentExpanded: { model.isSubagentExpanded($0) },
      markdown: { MarkdownCache.shared.blocks(for: $0) },
      isReading: readAloud.map { readAloud in { readAloud.isReading($0) } },
      offersAside: model.offersAside)
    var page: [ConversationTextBlock] = []
    if firstShown > 0 { page.append(ConversationTextBuilder.earlierMessages(count: firstShown)) }
    var kept:
      [String: (
        block: ConversationBlock, context: Context, day: String?, text: ConversationTextBlock
      )] = [:]
    let usesMarks = model.usesMoments
    let days = model.days
    for block in blocks[firstShown..<(endShown ?? blocks.count)] {
      var text: ConversationTextBlock
      // The clock is read again at midnight: « Today » becomes « Yesterday ».
      let day = days.day(opening: block.id).map {
        ConversationDates.day($0, now: model.clock.now, calendar: model.clock.calendar)
      }
      if let cached = cache[block.id], cached.context == context, cached.day == day,
        cached.block == block
      {
        text = cached.text
      } else {
        text = builder.block(block, day: day)
      }
      // Not in what is kept: a bookmark set or taken away writes its block alone.
      text.marked = []
      if !usesMarks {
        text.mark = nil
      } else if model.isBookmarked(block) {
        text.mark = .set
        text.marked = Set(model.bookmarkUnits(in: block))
      } else {
        text.mark = block.bookmarkMarkdown == nil ? nil : .offered
      }
      // Nor is whether its command can be run, read only where there is one.
      text.canRun =
        text.holdsCommand && model.promptFormat.shellEntry != nil ? model.canRunShellCommand : nil
      kept[block.id] = (block, context, day, text)
      page.append(text)
    }
    if let endShown {
      page.append(ConversationTextBuilder.laterMessages(count: blocks.count - endShown))
    }
    cache = kept
    firstID = blocks.indices.contains(firstShown) ? blocks[firstShown].id : nil
    return page
  }

  /// A page in the middle stays on its messages when blocks before it are put together, or apart:
  /// the settings group the tools and the reasoning.
  private func keepPlace(in blocks: [ConversationBlock]) {
    guard let end = endShown, let firstID, blocks.indices.contains(firstShown),
      blocks[firstShown].id != firstID
    else { return }
    // The first of the page still there, when its own first one is gone.
    let indices = Dictionary(
      blocks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    let ids = shown.filter { !$0.isPageLine }.map(\.id)
    guard let first = ids.lazy.compactMap({ indices[$0] }).first else { return }
    let last = ids.reversed().lazy.compactMap { indices[$0] }.first ?? first
    let count = end - firstShown
    firstShown = first
    endShown = max(last + 1, min(first + count, first + pageSize))
  }
}
