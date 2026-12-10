import AppKit
import SwiftUI
import VibeApplication
import VibePresentation

/// The type of the moments' preview, the conversation's own: a bookmark's words as the messages
/// read them — the theme's font, at the conversation's size —, who wrote them as a relayed
/// message's summary does.
struct MomentPreviewStyle {
  let textSize: Double
  let headingFont: Font
  /// A bookmark's message.
  let excerptFont: Font
  /// What happened, for the other moments.
  let eventFont: Font
  /// What the user answered a question.
  let answerFont: Font

  init(theme: ConversationTheme, appearance: ConversationAppearance) {
    textSize = appearance.textSize.pointSize
    headingFont = theme.interfaceFont(size: textSize * 0.86, weight: .semibold)
    excerptFont = theme.messageFont(size: textSize)
    eventFont = theme.interfaceFont(size: textSize)
    answerFont = theme.interfaceFont(size: textSize * 0.86)
  }
}

/// What the preview of moments says, one item for each: a bookmark's message — who wrote it,
/// when, its start —, or what happened and when. The same for an icon of the overview and for one
/// of the margin (#608): both are read here, and drawn by `MomentPreview`. Read only while the
/// pointer is on an icon.
@MainActor
struct MomentPreviewContent: Equatable {
  struct Item: Equatable {
    /// Who wrote a bookmark's message, or a moment's kind; and when.
    var heading: String?
    /// What happened, or the start of a bookmark's message.
    var label: String
    /// A bookmark's message: in the type of the messages rather than the interface's.
    var isExcerpt: Bool
    /// What the user answered a question.
    var answer: String?
  }

  var items: [Item]
  /// Moments of the icon left out, past `overviewLimit`.
  var more = 0

  /// An icon of the overview tells no more moments than that: far back in a very long
  /// conversation drawn on a logarithmic scale, one icon stands for hundreds.
  static let overviewLimit = 8

  init(moments: [(moment: ConversationMoment, block: ConversationBlock?)], agentName: String) {
    items = moments.map { Self.item(of: $0.moment, block: $0.block, agentName: agentName) }
  }

  /// An icon of the overview: the moments drawn with it, each with its own block.
  init(
    placed all: some Collection<ConversationMoments.Placed>, model: ConversationModel,
    limit: Int = .max
  ) {
    let placed = all.prefix(limit)
    let blocks = model.blocks
    self.init(
      moments: placed.map {
        ($0.moment, blocks.indices.contains($0.blockIndex) ? blocks[$0.blockIndex] : nil)
      },
      agentName: model.agentName)
    for (index, item) in placed.enumerated() where item.moment.kind == .bookmark {
      if model.blocks.indices.contains(item.blockIndex),
        let unit = model.units(in: model.blocks[item.blockIndex]).first(where: {
          $0.index == item.moment.unit
        })
      {
        items[index].label = unit.text
      }
    }
    more = all.count - placed.count
  }

  /// An icon of the margin (#608): the block's moments, as its icon draws them, or its bookmark.
  /// `nil` when there is none — a bookmark just taken away.
  init?(
    margin target: ConversationMarginPreview.Target, of block: ConversationBlock,
    model: ConversationModel, appearance: ConversationAppearance
  ) {
    let moments: [ConversationMoment]
    switch target {
    case .moments:
      moments = MomentGutterMark.moments(of: block, model: model, appearance: appearance)
    case .bookmark, .paragraphBookmark:
      let unit: Int
      if case .paragraphBookmark(let index) = target { unit = index } else { unit = 0 }
      moments =
        ConversationMoments.bookmarks(of: block, at: 0, in: model.bookmarks).first {
          $0.moment.unit == unit
        }.map { [$0.moment] }
        ?? []
    }
    guard !moments.isEmpty else { return nil }
    self.init(moments: moments.map { ($0, block) }, agentName: model.agentName)
    for (index, moment) in moments.enumerated() where moment.kind == .bookmark {
      if let unit = model.units(in: block).first(where: { $0.index == moment.unit }) {
        items[index].label = unit.text
      }
    }
  }

  private static func item(
    of moment: ConversationMoment, block: ConversationBlock?, agentName: String
  ) -> Item {
    Item(
      heading: heading(of: moment, block: block, agentName: agentName),
      label: MomentPresentation.label(of: moment, block: block),
      isExcerpt: moment.kind == .bookmark || moment.kind == .message,
      answer: MomentPresentation.answer(of: moment))
  }

  /// A bookmark's: who wrote its message — Polyvibe or a coordinator for one relayed to the
  /// session (#568) —, and when. Another moment's: its kind, and when.
  private static func heading(
    of moment: ConversationMoment, block: ConversationBlock?, agentName: String
  ) -> String? {
    let time = MomentPresentation.time(of: moment.date)
    let who: String
    if moment.kind == .bookmark || moment.kind == .message {
      guard let block, let author = author(of: block, agent: agentName) else {
        return MomentPresentation.name(of: moment.kind)
      }
      who = author
    } else {
      who = MomentPresentation.name(of: moment.kind)
    }
    return time.map { "\(who) · \($0)" } ?? who
  }

  private static func author(of block: ConversationBlock, agent: String) -> String? {
    guard case .entry(let entry) = block else { return nil }
    switch entry.content {
    case .userPrompt:
      switch ConversationModel.relayedMessage(of: block)?.sender {
      case .application: return "Polyvibe"
      case .coordinator(let name):
        return String(localized: "Coordinator “\(name)”", bundle: .module)
      case nil: return String(localized: "You", bundle: .module)
      }
    case .agentText: return agent
    default: return nil
    }
  }
}

/// The moments under the pointer, beside the overview or below an icon of the margin, in the
/// conversation's own type.
struct MomentPreview: View {
  let content: MomentPreviewContent
  let theme: ConversationTheme
  @Environment(\.conversationAppearance) private var appearance

  var body: some View {
    let style = MomentPreviewStyle(theme: theme, appearance: appearance)
    VStack(alignment: .leading, spacing: 7) {
      ForEach(Array(content.items.enumerated()), id: \.offset) { _, item in
        VStack(alignment: .leading, spacing: 3) {
          if let heading = item.heading {
            Text(heading)
              .font(style.headingFont)
              .foregroundStyle(theme.secondaryText.color)
              .lineLimit(1)
          }
          if !item.label.isEmpty {
            Text(item.label)
              .font(item.isExcerpt ? style.excerptFont : style.eventFont)
              .foregroundStyle(theme.text.color)
              .lineLimit(3)
          }
          if let answer = item.answer {
            Text(answer)
              .font(style.answerFont)
              .foregroundStyle(theme.secondaryText.color)
              .lineLimit(2)
          }
        }
      }
      if content.more > 0 {
        Text(verbatim: "+\(content.more.formatted())")
          .font(style.headingFont)
          .foregroundStyle(theme.secondaryText.color)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
  }
}

// MARK: - The margin's preview (#608)

/// Tells the margin's preview when the pointer is on the icon it is applied to, and where the
/// icon is. Its place is read only while the pointer is on it: a row built by a scroll adds the
/// hover's tracking and the state it keeps, nothing that runs before the pointer comes.
struct MarginPreviewSource: ViewModifier {
  let preview: ConversationMarginPreview
  let blockID: String
  let target: ConversationMarginPreview.Target
  /// Whether it has something to show: a bookmark not set has none.
  var isEnabled = true
  /// Told when the pointer comes onto the icon and leaves it: the icon's own look, with the same
  /// tracking.
  var hovered: ((Bool) -> Void)?
  @State private var isHovered = false
  @State private var anchor: CGRect?

  func body(content: Content) -> some View {
    content
      .onContinuousHover { phase in
        switch phase {
        case .active:
          if !isHovered {
            isHovered = true
            hovered?(true)
          }
          show(at: anchor)
        case .ended:
          isHovered = false
          hovered?(false)
          anchor = nil
          preview.pointerLeft(blockID: blockID, target: target)
        }
      }
      .background {
        if isHovered {
          Color.clear.onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(ConversationView.viewportSpace))
          } action: { frame in
            let moved = anchor != nil
            anchor = frame
            if moved {
              preview.iconMoved(blockID: blockID, target: target, anchor: frame)
            } else {
              // Its place read for the first time, the pointer just come onto it.
              show(at: frame)
            }
          }
        }
      }
      .onChange(of: isEnabled) {
        if isEnabled {
          show(at: anchor)
        } else {
          preview.pointerLeft(blockID: blockID, target: target)
        }
      }
      // Its row gone with the pointer on it.
      .onDisappear {
        guard isHovered else { return }
        isHovered = false
        anchor = nil
        hovered?(false)
        preview.pointerLeft(blockID: blockID, target: target)
      }
  }

  private func show(at anchor: CGRect?) {
    guard isEnabled, let anchor else { return }
    preview.pointerOn(blockID: blockID, target: target, anchor: anchor)
  }
}

/// The preview of the margin's icon the pointer is on, over the messages (#608). Drawn above the
/// list rather than in the icon's row, which the rows below it would cover, and in a view of its
/// own: the pointer coming and going redraws it alone, never the messages.
struct MarginPreviewOverlay: View {
  let model: ConversationModel
  let theme: ConversationTheme
  @Environment(\.conversationAppearance) private var appearance

  var body: some View {
    if let hover = model.marginPreview.hover,
      let block = model.marginPreview.hoveredBlock(in: model.blocks),
      let content = MomentPreviewContent(
        margin: hover.target, of: block, model: model, appearance: appearance)
    {
      GeometryReader { geometry in
        let origin = geometry.frame(in: .named(ConversationView.viewportSpace)).origin
        let anchor = hover.anchor.offsetBy(dx: -origin.x, dy: -origin.y)
        MarginPreviewPlacement(
          anchor: anchor,
          // Below the toolbar the messages scroll under, above the composer.
          insets: (geometry.safeAreaInsets.top, geometry.safeAreaInsets.bottom),
          width: ConversationOverviewLayout.previewWidth(
            textSize: MomentPreviewStyle(theme: theme, appearance: appearance).textSize,
            room: geometry.size.width - anchor.minX)
        ) {
          MomentPreview(content: content, theme: theme)
        }
      }
      .allowsHitTesting(false)
      // VoiceOver reads the icon's own label: the preview is what the eye gets of it.
      .accessibilityHidden(true)
    }
  }
}

/// Lays the margin's preview where `ConversationOverviewLayout.marginPreviewOrigin` puts it, from
/// the size it takes at `width` at most.
private struct MarginPreviewPlacement: Layout {
  let anchor: CGRect
  let insets: (top: Double, bottom: Double)
  let width: Double

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for subview in subviews {
      let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
      let origin = ConversationOverviewLayout.marginPreviewOrigin(
        iconMinX: anchor.minX, iconMinY: anchor.minY, iconMaxY: anchor.maxY,
        previewWidth: size.width, previewHeight: size.height, paneWidth: bounds.width,
        paneTop: insets.top, paneBottom: bounds.height - insets.bottom)
      subview.place(
        at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
        proposal: ProposedViewSize(size))
    }
  }
}
