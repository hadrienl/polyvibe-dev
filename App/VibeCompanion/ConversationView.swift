import Combine
import CompanionCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A session's conversation, live (#400): the Mac sends it whole at each change while it is shown.
/// What the agent waits for is answered in a card above the field; the field writes to the agent.
struct ConversationView: View {
  let sessionID: String
  @Environment(RemoteChannel.self) private var channel
  @State private var draft = ""
  @State private var replyTarget: RemoteReply?
  @State private var preparingReply = false
  @State private var replyRequest = UUID()
  @State private var sendingReply = false
  @State private var scrollTarget: String?
  /// Whether the end is followed, and what arrived while the reader was above (#699).
  @State private var following = ConversationFollowing()
  /// Where the first entry was, for the reader to stay in place when earlier ones come (#936).
  @State private var topKeeper = ConversationTopKeeper()
  @State private var highlightedID: String?
  @State private var highlightRequest = UUID()
  @State private var returnToID: String?
  @State private var inspectedReply: RemoteReply?
  @State private var showsQuote = false
  @Environment(\.scenePhase) private var scenePhase
  @State private var calendar = Calendar.current
  @State private var calendarNow = Date.now
  @State private var days = RemoteConversationDays()
  /// The screen's height: what a request's card may take of it.
  @State private var height: CGFloat = 800
  @FocusState private var fieldFocused: Bool
  /// The field's cursor: where a dictation writes (#701).
  @State private var selection: TextSelection?
  /// The files joined to the next message.
  @State private var files: [RemoteOutgoingFile] = []
  /// Its files on their way to the Mac, ahead of it (#698), or read for an older Mac.
  @State private var sendingFiles = false
  /// The keyboard was up when files were sent: the field, locked while they go, closes it, and it
  /// comes back when they are on the Mac.
  @State private var refocusAfterUpload = false
  /// Files picked but still being read, a video copied out of the photo library for one: shown
  /// in the composer as soon as they are picked, and the message waits for them.
  @State private var importing: [UUID] = []
  /// What reads each of them, cancelled with its capsule's ✕: a video in iCloud Photos, picked
  /// without a network, may never come.
  @State private var importTasks: [UUID: Task<Void, Never>] = [:]
  @State private var photoItems: [PhotosPickerItem] = []
  /// What the field does with an image or a file pasted in it (#728).
  @State private var paste = ComposerPaste()
  @State private var showsPhotos = false
  @State private var showsCamera = false
  @State private var showsFiles = false
  @State private var showsCloseConfirmation = false
  @State private var showsUsage = false
  @Environment(\.locale) private var locale

  private var usage: RemoteSessionUsage? {
    guard let usage = channel.sessionUsage, usage.sessionID == sessionID, usage.hasFigures
    else { return nil }
    return usage
  }

  private var session: RemoteSession? { channel.sessions.first { $0.id == sessionID } }
  private var conversation: RemoteConversation? {
    channel.conversation?.sessionID == sessionID ? channel.conversation : nil
  }

  @Environment(\.colorScheme) private var colorScheme

  /// The session's theme, as the Mac draws its conversation (#274), in the phone's appearance.
  private var palette: ConversationPalette {
    guard let theme = conversation?.theme ?? lastTheme else { return .system }
    return ConversationPalette(
      colorScheme == .dark ? theme.dark : theme.light, font: theme.fontStyle)
  }
  /// Kept while a conversation reloads, so that the colours do not flash.
  @State private var lastTheme: RemoteTheme?
  @State private var showsWeb = false
  @State private var showsDevices = false

  var body: some View {
    conversationScroll
      .background(palette.background.ignoresSafeArea())
      .foregroundStyle(palette.text)
      .fontDesign(palette.fontDesign)
      .tint(palette.accent)
      .environment(\.conversationPalette, palette)
      .onChange(of: conversation?.entries, initial: true) { _, entries in
        days = RemoteConversationDays(entries: entries ?? [], calendar: calendar)
      }
      .onChange(of: draft) { _, _ in saveDraft() }
      .onChange(of: files) { _, _ in saveDraft() }
      .onChange(of: replyTarget) { _, _ in saveDraft() }
      .onChange(of: scenePhase) { _, phase in if phase == .active { refreshCalendar() } }
      .onReceive(
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
          .merge(
            with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
            NotificationCenter.default.publisher(
              for: UIApplication.significantTimeChangeNotification),
            NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)
          )
          .receive(on: RunLoop.main)
      ) { _ in refreshCalendar() }
      .onChange(of: conversation?.theme) { _, theme in if let theme { lastTheme = theme } }
      .scrollDismissesKeyboard(.interactively)
      // The whole screen's, keyboard and request card aside: what the card may take of it does
      // not move with the card itself.
      .background {
        Color.clear.ignoresSafeArea()
          .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { composerArea }
      // Still the back button's label of the views pushed on top: the bar shows the header.
      .navigationTitle(session?.name ?? "")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if let session {
          ToolbarItem(placement: .principal) {
            SessionUsageHeader(title: session.name, state: activitySubtitle(session), usage: usage)
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Web View", systemImage: "globe") { showsWeb = true }
        }
        ToolbarItem(placement: .topBarTrailing) {
          // A view of its own here, one view showing at a time on the phone.
          Button {
            showsDevices = true
          } label: {
            Label {
              Text("Simulators")
            } icon: {
              Image(systemName: "iphone")
            }
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu("More", systemImage: "ellipsis") {
            if let usage {
              Button {
                showsUsage = true
              } label: {
                Label {
                  Text("Usage")
                  Text(verbatim: SessionUsageWords.summary(usage, locale: locale, family: false))
                } icon: {
                  SessionUsageRing.image(percent: usage.context?.percentUsed)
                }
              }
              Divider()
            }
            Button("Close Session", systemImage: "power", role: .destructive) {
              showsCloseConfirmation = true
            }
            .disabled(session == nil || session?.activity == .stopped)
          }
        }
      }
      .confirmationDialog(
        "Close the session?", isPresented: $showsCloseConfirmation, titleVisibility: .visible
      ) {
        Button("Close Session", role: .destructive) { channel.close(sessionID) }
      } message: {
        Text("The agent stops. The session keeps its conversation and can be restarted.")
      }
      .sheet(isPresented: $showsQuote) { quoteSheet }
      .sheet(isPresented: $showsUsage) { SessionUsageSheet(sessionID: sessionID) }
      .navigationDestination(isPresented: $showsWeb) { WebMirrorView(sessionID: sessionID) }
      .navigationDestination(isPresented: $showsDevices) { DeviceListScreen() }
      .onAppear {
        if let saved = channel.conversationDrafts[sessionID] {
          draft = saved.text
          files = saved.files
          replyTarget = saved.reply
        }
        refreshCalendar()
        if channel.conversation?.sessionID != sessionID { channel.show(sessionID) }
      }
      // Still followed under a view pushed on top: coming back shows it at once, nothing reloads.
      .onDisappear {
        if !showsWeb, !showsDevices { channel.hide(sessionID) }
        // It holds this view, which holds it: given again when the field is focused.
        paste.receive = { _, _ in }
      }
  }

  private var conversationScroll: some View {
    ScrollViewReader { proxy in
      conversationRows
        // Holds the view at the end as the agent writes, while it is there; once the reader went
        // up, what they read stays in place, and what arrives is counted instead (#699).
        .defaultScrollAnchor(.bottom)
        .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, geometry in
          following.read(geometry)
          topKeeper.geometry = geometry
          // Within a screen of the top: the page before is asked for, once (#936).
          if conversation?.hasEarlier == true, topKeeper.isNearTop {
            channel.showEarlier(sessionID)
          }
        }
        .onScrollPhaseChange { _, phase in following.scrollPhaseChanged(to: phase) }
        // Keyed on the last entry alone: entries added at the end change it, nothing else does.
        .onChange(of: conversation?.entries.last?.id) { previousLast, _ in
          following.entriesChanged(
            previousLast: previousLast, entries: conversation?.entries.map(\.id) ?? [])
        }
        // Earlier entries came in above (#936): the one that was first is put back where it was,
        // rather than pushed down by them. Not at the end, which the bottom anchor holds.
        .onChange(of: conversation?.entries.first?.id) { previousFirst, _ in
          guard let previousFirst, !following.isFollowing,
            conversation?.entries.dropFirst().contains(where: { $0.id == previousFirst }) == true,
            let anchor = topKeeper.anchor(of: previousFirst)
          else { return }
          proxy.scrollTo(previousFirst, anchor: UnitPoint(x: 0.5, y: anchor))
        }
        // Below the last entry's margin: right at the end, where the anchor follows it again.
        .onChange(of: following.endRequest) { _, request in
          if request.animated {
            withAnimation {
              proxy.scrollTo(ConversationEnd.id, anchor: .bottom)
            } completion: {
              following.endAnimationCompleted(request.count)
            }
          } else {
            proxy.scrollTo(ConversationEnd.id, anchor: .bottom)
          }
        }
        // A jump, once: a position bound both ways would hold a row in place as the agent writes,
        // instead of following the end.
        .onChange(of: scrollTarget) { _, target in
          guard let target else { return }
          following.jumpedAway()
          withAnimation {
            proxy.scrollTo(target, anchor: .center)
          } completion: {
            // An entry in the last screen leaves the view at the end, without a reading saying so.
            following.jumpLanded()
          }
          scrollTarget = nil
        }
        // Over the messages, just above the composer: the overlay keeps to the safe area, which
        // the composer's inset reduces. Not with the way back to a reply, as on the Mac: one
        // button down there at a time.
        .overlay(alignment: .bottom) {
          if returnToID == nil {
            JumpToBottomButton(following: following).padding(.bottom, 8)
          }
        }
    }
  }

  private var conversationRows: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        if conversation == nil {
          ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
        } else if conversation?.hasEarlier == true {
          // Asked for as the reader comes near it: shown until the earlier entries replace it.
          ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityLabel(
              Text(
                "Loading earlier messages",
                comment:
                  "At the top of a conversation, while its earlier messages come from the Mac (#936)."
              ))
        }
        let firstID = conversation?.entries.first?.id
        ForEach(conversation?.entries ?? []) { entry in
          if let day = days.day(opening: entry.id) {
            ConversationDaySeparator(day: day, now: calendarNow, calendar: calendar)
          }
          EntryView(
            entry: entry, runsIn: canRun ? sessionID : nil, calendar: calendar,
            agentName: session?.agentName ?? String(localized: "The agent"),
            canReply: canReply,
            reply: { entry, excerpt in prepareReply(entry, excerpt: excerpt) },
            showSource: { quote in showSource(quote, replyID: entry.id) }
          )
          .equatable()
          .padding(.vertical, 2)
          .background(
            highlightedID == entry.id ? palette.accent.opacity(0.15) : .clear,
            in: .rect(cornerRadius: 10)
          )
          .id(entry.id)
          // The first entry's place in the content: where it is put back when earlier ones come.
          .onGeometryChange(
            for: CGRect?.self,
            of: { entry.id == firstID ? $0.frame(in: .named(ConversationTopKeeper.space)) : nil }
          ) { frame in
            if let frame { topKeeper.firstFrame = (entry.id, frame) }
          }
          // Scrolled back to the reply by hand: the way back is no longer needed.
          .onScrollVisibilityChange(threshold: 0.5) { visible in
            if visible, entry.id == returnToID { returnToID = nil }
          }
        }

      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .coordinateSpace(.named(ConversationTopKeeper.space))
      // What a jump to the end aims at: the last entry would leave its margin below (#699).
      .overlay(alignment: .bottom) { Color.clear.frame(height: 0).id(ConversationEnd.id) }
    }
  }

  private var composerArea: some View {
    VStack(spacing: 8) {
      if let returnToID {
        Button("Back to Your Reply", systemImage: "arrow.down") {
          scrollTarget = returnToID
          self.returnToID = nil
        }.font(.footnote).buttonStyle(.bordered)
      }
      if isWorking, conversation?.request == nil {
        WorkingLine(
          agent: session?.agentName ?? String(localized: "The agent"), tool: runningTool,
          interrupt: { channel.interrupt(sessionID) })
      }
      if let request = conversation?.request {
        RequestCard(request: request, sessionID: sessionID, maxHeight: height * 0.5)
          .padding(.horizontal, 12)
      }
      if let session, session.activity == .stopped {
        closedBar(session)
      } else {
        inputBar
      }
    }
    .padding(.bottom, 6)
  }

  private var quoteSheet: some View {
    NavigationStack {
      ScrollView {
        if let inspectedReply {
          Text(verbatim: inspectedReply.excerpt).textSelection(.enabled).padding()
          if !sourceIsLoaded(inspectedReply) {
            Text("Original message not loaded").font(.footnote).foregroundStyle(.secondary)
          }
        }
      }
      .navigationTitle("Quoted passage")
      .toolbar { Button("Done") { showsQuote = false } }
    }
    .presentationDetents([.medium, .large])
  }

  /// One clock per conversation, refreshed on return and calendar changes, never per row.
  private func refreshCalendar() {
    calendar = .current
    calendarNow = .now
    days = RemoteConversationDays(entries: conversation?.entries ?? [], calendar: calendar)
  }

  /// Whether a command the agent wrote for the user can be run from its block (#548): not for an
  /// agent without a shell mode — the command would go as a message —, nor for a session whose
  /// agent does not run, nor while it waits on a request — the Mac would take the command for the
  /// answer.
  private var canRun: Bool {
    guard let session, session.hasShellMode != false, conversation?.request == nil
    else { return false }
    return session.activity != .stopped && session.activity != .needsAttention
  }

  private func activitySubtitle(_ session: RemoteSession) -> String {
    switch session.activity {
    case .working: return String(localized: "\(session.agentName) is working")
    case .needsAttention: return String(localized: "\(session.agentName) is waiting for you")
    case .idle: return String(localized: "\(session.agentName) · your turn")
    case .stopped: return String(localized: "\(session.agentName) · stopped")
    }
  }

  /// In place of the field for a session whose agent does not run: nothing typed there would
  /// reach anyone, as on the Mac.
  private func closedBar(_ session: RemoteSession) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(session.hasStarted ? "Session Closed" : "Session Never Started")
          .font(.subheadline.weight(.semibold))
        Text(
          session.hasStarted
            ? "Its agent no longer runs. Restart it to write to it."
            : "Start its agent to write to it."
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      Button(session.hasStarted ? "Restart" : "Start", systemImage: "play.fill") {
        channel.restart(sessionID)
      }
      .buttonStyle(.glassProminent)
    }
    .padding(14)
    .glassEffect(.regular, in: .rect(cornerRadius: 22))
    .padding(.horizontal, 12)
  }

  /// The agent at work: said by its activity, or by a tool still running — an agent without
  /// hooks says nothing of its work.
  private var isWorking: Bool {
    if session?.activity == .working { return true }
    guard session?.activity != .stopped,
      case .tool(_, _, _, true, _) = conversation?.entries.last?.kind
    else { return false }
    return true
  }

  /// The tool the agent runs now, as its row reads.
  private var runningTool: String? {
    guard case .tool(_, let title, _, true, _) = conversation?.entries.last?.kind else {
      return nil
    }
    return title
  }

  private func saveDraft() {
    let saved = RemoteConversationDraft(text: draft, files: files, reply: replyTarget)
    channel.conversationDrafts[sessionID] = saved.isEmpty ? nil : saved
  }

  private var canReply: Bool {
    CompanionRemote.takesReplies(channel.macProtocolVersion) && channel.phase == .connected
      && session?.activity != .stopped && conversation?.request == nil && !sendingReply
  }

  private func prepareReply(_ entry: RemoteEntry, excerpt: String) {
    let request = UUID()
    replyRequest = request
    preparingReply = true
    Task { @MainActor in
      let prepared = await channel.prepareReply(to: entry, excerpt: excerpt, in: sessionID)
      guard replyRequest == request else { return }
      preparingReply = false
      if let prepared {
        replyTarget = prepared
        saveDraft()
        fieldFocused = true
      } else {
        channel.failure = .other(
          String(
            localized: "This passage could not be quoted. Try again while connected to the Mac."))
      }
    }
  }

  private func sourceIsLoaded(_ quote: RemoteReply) -> Bool {
    guard let id = quote.sourceID else { return false }
    return conversation?.entries.contains { $0.id == id } == true
  }

  private func inspect(_ quote: RemoteReply) {
    inspectedReply = quote
    showsQuote = true
  }

  private func showSource(_ quote: RemoteReply, replyID: String) {
    guard sourceIsLoaded(quote), let id = quote.sourceID else {
      returnToID = nil
      inspect(quote)
      return
    }
    returnToID = replyID
    let request = UUID()
    highlightRequest = request
    scrollTarget = id
    withAnimation { highlightedID = id }
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1_600))
      if highlightRequest == request { highlightedID = nil }
    }
  }

  private var canSend: Bool {
    !preparingReply && !sendingReply && !isSendingFiles && importing.isEmpty
      && channel.phase == .connected
      && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty)
  }

  /// Also while a previous view of this conversation sends them.
  private var isSendingFiles: Bool {
    sendingFiles || isUploadingFiles
  }

  /// The files on their way, before the Mac has them all: the message is then sent as written.
  private var isUploadingFiles: Bool { channel.uploadProgress[sessionID] != nil }

  private var inputBar: some View {
    VStack(spacing: 6) {
      if preparingReply { ProgressView().accessibilityLabel("Preparing reply") }
      if let replyTarget {
        HStack(alignment: .top) {
          ConversationReplyQuote(
            reply: replyTarget, agentName: session?.agentName ?? String(localized: "The agent"),
            action: { inspect(replyTarget) }, composing: true)
          Button("Remove quote", systemImage: "xmark") {
            self.replyTarget = nil
            replyRequest = UUID()
            preparingReply = false
            fieldFocused = true
          }.labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
        }
        .padding(10)
        .background(palette.raised, in: .rect(cornerRadius: 12))
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
      }
      if !files.isEmpty || !importing.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(files) { file in
              HStack(spacing: 4) {
                Image(systemName: Self.symbol(of: file.name))
                Text(verbatim: file.name).lineLimit(1)
                // Not while it goes: the sending is cancelled below, all files at once.
                if !isSendingFiles {
                  Button("Remove", systemImage: "xmark.circle.fill") {
                    files.removeAll { $0.id == file.id }
                    OutgoingFiles.discard([file])
                  }
                  .labelStyle(.iconOnly)
                  .foregroundStyle(.secondary)
                }
              }
              .font(.caption)
              .padding(.horizontal, 10)
              .padding(.vertical, 6)
              .glassEffect(.regular, in: Capsule())
            }
            ForEach(importing, id: \.self) { id in
              HStack(spacing: 4) {
                HStack(spacing: 6) {
                  ProgressView().controlSize(.mini)
                  Text("Loading…")
                }
                .accessibilityElement(children: .combine)
                Button("Cancel", systemImage: "xmark.circle.fill") { cancelImport(id) }
                  .labelStyle(.iconOnly)
              }
              .font(.caption)
              .foregroundStyle(.secondary)
              .padding(.horizontal, 10)
              .padding(.vertical, 6)
              .glassEffect(.regular, in: Capsule())
            }
          }
          .padding(.horizontal, 12)
        }
      }
      if let progress = channel.uploadProgress[sessionID] {
        uploadProgress(progress)
      }
      HStack(alignment: .bottom, spacing: 8) {
        Menu {
          Button("Photos", systemImage: "photo.on.rectangle") { showsPhotos = true }
          Button("Camera", systemImage: "camera") { showsCamera = true }
            .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
          Button("Files", systemImage: "folder") { showsFiles = true }
        } label: {
          Image(systemName: "plus")
            .font(.body.weight(.semibold))
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .disabled(isSendingFiles)
        .accessibilityLabel("Attach a Photo, a Video or a File")
        TextField(
          "Message \(session?.agentName ?? String(localized: "the agent"))…", text: $draft,
          selection: $selection, axis: .vertical
        )
        .lineLimit(1...6)
        .focused($fieldFocused)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        // The message goes as written once its files reach the Mac: not changed until then.
        // Typed while the Mac confirms it, the next one stays.
        .disabled(isUploadingFiles)
        .onChange(of: isUploadingFiles) { _, uploading in
          guard !uploading, refocusAfterUpload else { return }
          refocusAfterUpload = false
          fieldFocused = true
        }
        // Focused, the field is the first responder only after this change: given its paste then.
        .onChange(of: fieldFocused) { _, focused in
          guard focused else { return }
          paste.receive = { provider, kind in joinPasted(provider, kind) }
          Task { @MainActor in paste.attachToFocusedField() }
        }
        DictationButton(draft: $draft, selection: $selection)
          .disabled(isUploadingFiles || sendingReply)
        Button {
          let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
          guard canSend else { return }
          returnToID = nil
          // What the reader writes is read at the end, not counted there as news.
          following.jumpToEnd()
          send(text)
        } label: {
          Image(systemName: "arrow.up")
            .font(.body.weight(.bold))
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .disabled(!canSend)
        .accessibilityLabel("Send")
      }
      .padding(.horizontal, 12)
    }
    // A message whose files a previous view of this conversation was sending went meanwhile:
    // what went leaves this composer too.
    .onChange(of: channel.conversationDrafts[sessionID]) { _, saved in
      // Only then: typing changes the text alone, and is never overwritten.
      guard !sendingFiles, (saved?.files ?? []) != files else { return }
      files = saved?.files ?? []
      draft = saved?.text ?? ""
    }
    .photosPicker(
      isPresented: $showsPhotos, selection: $photoItems, maxSelectionCount: 5,
      matching: .any(of: [.images, .videos])
    )
    .onChange(of: photoItems) { _, items in
      guard !items.isEmpty else { return }
      photoItems = []
      for (index, item) in items.enumerated() {
        importFile {
          // A video as a file, under its own extension: never decoded, never whole in memory.
          if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else {
              if !Task.isCancelled {
                channel.failure = .other(
                  String(localized: "This video couldn’t be loaded from the photo library."))
              }
              return nil
            }
            return movie.file
          }
          guard let data = try? await item.loadTransferable(type: Data.self),
            let jpeg = Self.jpeg(UIImage(data: data))
          else { return nil }
          return RemoteOutgoingFile(name: "photo-\(Self.stamp())-\(index + 1).jpg", data: jpeg)
        }
      }
    }
    .fullScreenCover(isPresented: $showsCamera) {
      CameraPicker { captured in
        switch captured {
        case .photo(let image):
          if let jpeg = Self.jpeg(image) {
            join(RemoteOutgoingFile(name: "photo-\(Self.stamp()).jpg", data: jpeg))
          }
        case .movie(let url):
          let pathExtension = url.pathExtension.isEmpty ? "mov" : url.pathExtension
          let name = "video-\(Self.stamp()).\(pathExtension)"
          if let file = try? OutgoingFiles.keep(url, named: name, moving: true) { join(file) }
        }
      }
      .ignoresSafeArea()
    }
    .fileImporter(
      isPresented: $showsFiles, allowedContentTypes: [.item], allowsMultipleSelection: true
    ) { result in
      guard case .success(let urls) = result else { return }
      for url in urls {
        importFile {
          // Measured, then copied, away from the main actor: a document may weigh hundreds of
          // megabytes, and one too large is never copied.
          let length = await Task.detached {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return OutgoingFiles.length(of: url)
          }.value
          guard canJoin(length ?? 0, named: url.lastPathComponent) else { return nil }
          let kept = await Task.detached { () -> RemoteOutgoingFile? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try? OutgoingFiles.keep(url, named: url.lastPathComponent)
          }.value
          guard let kept else {
            channel.failure = .other(
              String(localized: "“\(url.lastPathComponent)” couldn’t be read. Attach it again."))
            return nil
          }
          return kept
        }
      }
    }
  }

  /// Reads a picked file under a "Loading…" capsule, then joins it to the next message, which
  /// waits for it; each file on its own, so that one slow video holds up only itself.
  private func importFile(_ read: @escaping @MainActor () async -> RemoteOutgoingFile?) {
    let id = UUID()
    importing.append(id)
    importTasks[id] = Task { @MainActor in
      let file = await read()
      // Cancelled meanwhile: its copy, if it came all the same, is not kept.
      guard importing.contains(id) else {
        if let file { OutgoingFiles.discard([file]) }
        return
      }
      importing.removeAll { $0 == id }
      importTasks[id] = nil
      if let file { join(file) }
    }
  }

  /// Joins an image or a file pasted in the field (#728) as one picked with "+" would be: an image
  /// as a JPEG, as a photo is, any other file under its own extension.
  private func joinPasted(_ provider: NSItemProvider, _ kind: RemotePaste) {
    // Not while files go, as "+" is not: the paste of a file does nothing then.
    guard !isSendingFiles else { return }
    let name = "pasted-\(Self.stamp())-\(paste.nextNumber())"
    let unreadable = String(localized: "What was pasted couldn’t be read. Paste it again.")
    switch kind {
    case .text:
      return
    case .image:
      importFile {
        guard let jpeg = Self.jpeg(await ComposerPaste.image(from: provider)) else {
          if !Task.isCancelled { channel.failure = .other(unreadable) }
          return nil
        }
        return RemoteOutgoingFile(name: "\(name).jpg", data: jpeg)
      }
    case .file(let typeIdentifier):
      let fileName = RemotePaste.fileName(
        suggested: provider.suggestedName, typeIdentifier: typeIdentifier, fallback: name)
      let limit = RemoteOutgoingFile.maximumTotalLength(forMac: channel.macProtocolVersion)
      importFile {
        switch await OutgoingFiles.keep(
          provider, as: typeIdentifier, named: fileName, upTo: limit)
        {
        case .kept(let file):
          return file
        case .tooLarge(let length):
          // Said to the user.
          _ = canJoin(length, named: fileName)
          return nil
        case .unreadable:
          if !Task.isCancelled { channel.failure = .other(unreadable) }
          return nil
        }
      }
    }
  }

  private func cancelImport(_ id: UUID) {
    importing.removeAll { $0 == id }
    importTasks.removeValue(forKey: id)?.cancel()
  }

  /// Sends the message, its files ahead of it (#698): the composer keeps them, with how far they
  /// went, until they reach the Mac.
  private func send(_ text: String) {
    let sentFiles = files
    let reply = replyTarget
    guard !sentFiles.isEmpty || reply != nil else {
      channel.send(text, to: sessionID)
      draft = ""
      return
    }
    if reply != nil { sendingReply = true }
    sendingFiles = !sentFiles.isEmpty
    refocusAfterUpload = fieldFocused && !sentFiles.isEmpty
    Task { @MainActor in
      defer {
        sendingReply = false
        sendingFiles = false
        refocusAfterUpload = false
      }
      // `nil`: the files never went, and the channel said why, or the user cancelled them.
      guard
        let outcome = await channel.send(text, files: sentFiles, reply: reply, to: sessionID)
      else { return }
      // Not sent: everything stays for another try, the files with their copies.
      guard outcome.sent else {
        channel.failure =
          outcome.failure
          ?? .other(
            reply != nil
              ? String(
                localized: "Reply not confirmed. Check the conversation before sending again.")
              : String(
                localized: "Message not confirmed. Check the conversation before sending again."))
        return
      }
      clearSent(text, files: sentFiles)
      if outcome.quoted, replyTarget == reply { replyTarget = nil }
    }
  }

  /// What went leaves the composer, and the draft kept for the conversation: also when the user
  /// left it while its files were on their way. Their copies on the phone are deleted.
  private func clearSent(_ text: String, files sent: [RemoteOutgoingFile]) {
    if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
    let ids = Set(sent.map(\.id))
    files.removeAll { ids.contains($0.id) }
    if var saved = channel.conversationDrafts[sessionID] {
      saved.files.removeAll { ids.contains($0.id) }
      if saved.text.trimmingCharacters(in: .whitespacesAndNewlines) == text { saved.text = "" }
      channel.conversationDrafts[sessionID] = saved.isEmpty ? nil : saved
    }
    OutgoingFiles.discard(sent)
  }

  /// How much of the files the Mac has, while they are sent ahead of the message.
  private func uploadProgress(_ progress: Double) -> some View {
    HStack(spacing: 10) {
      ProgressView(value: progress) {
        Text("Sending files to the Mac…").font(.caption)
      } currentValueLabel: {
        Text(progress, format: .percent.precision(.fractionLength(0)))
          .font(.caption.monospacedDigit())
      }
      Button {
        channel.cancelUpload(for: sessionID)
      } label: {
        // The whole 44 points can be touched: a frame around the button would only place it.
        Image(systemName: "xmark.circle.fill")
          .font(.title3)
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .foregroundStyle(.secondary)
      .accessibilityLabel("Cancel Sending")
    }
    .padding(.horizontal, 16)
  }

  /// Joins a file to the next message, unless the message would then be too large for the Mac.
  private func join(_ file: RemoteOutgoingFile) {
    guard canJoin(file.length, named: file.name) else {
      OutgoingFiles.discard([file])
      return
    }
    files.append(file)
  }

  /// Whether a file of `length` bytes can join the message; said to the user when it can't.
  private func canJoin(_ length: Int, named name: String) -> Bool {
    let version = channel.macProtocolVersion
    guard !RemoteOutgoingFile.fits(length, joining: files, forMac: version) else { return true }
    let limit = Int64(RemoteOutgoingFile.maximumTotalLength(forMac: version))
      .formatted(.byteCount(style: .file))
    channel.failure = .other(
      String(localized: "“\(name)” can’t be attached: a message carries \(limit) at most."))
    return false
  }

  /// A photo as the agent reads it: 2048 pixels at most, in JPEG.
  static func jpeg(_ image: UIImage?) -> Data? {
    guard let image else { return nil }
    let longest = max(image.size.width, image.size.height)
    let scale = min(1, 2048 / max(longest, 1))
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: size))
    }
    return resized.jpegData(compressionQuality: 0.8)
  }

  static func stamp() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: Date())
  }

  /// The symbol of a joined file's chip: a photo, a video, or any other document.
  static func symbol(of name: String) -> String {
    guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else {
      return "doc"
    }
    if type.conforms(to: .image) { return "photo" }
    if type.conforms(to: .audiovisualContent) { return "video" }
    return "doc"
  }
}

/// The camera, as UIKit offers it: a photo, or a video (#698).
private struct CameraPicker: UIViewControllerRepresentable {
  enum Captured {
    case photo(UIImage)
    /// The camera's own file, gone once the picker is: copied at once.
    case movie(URL)
  }

  let take: (Captured) -> Void
  @Environment(\.dismiss) private var dismiss

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    let available = UIImagePickerController.availableMediaTypes(for: .camera) ?? []
    picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier].filter(
      available.contains)
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_: UIImagePickerController, context _: Context) {
    // The picker keeps no state of the view's to follow.
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  final class Coordinator: NSObject, UIImagePickerControllerDelegate,
    UINavigationControllerDelegate
  {
    let parent: CameraPicker
    init(_ parent: CameraPicker) { self.parent = parent }

    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      if let movie = info[.mediaURL] as? URL {
        parent.take(.movie(movie))
      } else if let image = info[.originalImage] as? UIImage {
        parent.take(.photo(image))
      }
      parent.dismiss()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      parent.dismiss()
    }
  }
}

private struct EntryView: View, Equatable {
  let entry: RemoteEntry
  /// The session a command written in one of the agent's code blocks is run in (#548); nil when
  /// none can be. A value, not a closure, so that an entry left unchanged is not drawn again.
  let runsIn: String?
  let calendar: Calendar
  let agentName: String
  /// Whether its passages can be replied to now (#633): `reply` is only called then.
  let canReply: Bool
  /// Actions, left out of the comparison: the conversation's state they reach is read when they
  /// run, so a row drawn before keeps working, and typing in the field redraws no row.
  let reply: (RemoteEntry, String) -> Void
  let showSource: (RemoteReply) -> Void
  @Environment(\.conversationPalette) private var palette

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.entry == rhs.entry && lhs.runsIn == rhs.runsIn && lhs.calendar == rhs.calendar
      && lhs.agentName == rhs.agentName && lhs.canReply == rhs.canReply
  }

  var body: some View {
    Group {
      if let relayed = entry.relayed {
        VStack(alignment: .leading, spacing: 6) {
          RelayedRow(relayed: relayed)
          ConversationMessageTime(date: entry.messageDate, calendar: calendar)
        }
      } else {
        message
      }
    }
    .accessibilityElement(children: .contain)
  }

  private var replyToEntry: ((String) -> Void)? {
    guard canReply else { return nil }
    return { [reply, entry] excerpt in reply(entry, excerpt) }
  }

  @ViewBuilder
  private var message: some View {
    switch entry.kind {
    case .user(let text, let attachments):
      VStack(alignment: .trailing, spacing: 6) {
        if let quote = entry.reply {
          ConversationReplyQuote(reply: quote, agentName: agentName, action: { showSource(quote) })
        }
        if !attachments.isEmpty {
          AttachmentStrip(attachments: attachments)
        }
        if !text.isEmpty {
          Text(verbatim: text)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .foregroundStyle(palette.bubbleText)
            .background(palette.bubble, in: .rect(cornerRadius: 18))
            .textSelection(.enabled)
        }
        ConversationMessageTime(date: entry.messageDate, calendar: calendar)
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
      .padding(.leading, 48)
    case .agent(let text):
      VStack(alignment: .leading, spacing: 10) {
        ForEach(Array(RemoteMarkdown.segments(text).enumerated()), id: \.offset) { _, segment in
          switch segment {
          case .prose(let prose):
            ReplySelectableText(
              text: Self.markdown(prose), color: UIColor(palette.text), design: palette.fontDesign,
              reply: replyToEntry
            )
            .frame(maxWidth: .infinity, alignment: .leading)
          case .code(let language, let code):
            CodeBlock(
              language: language, code: code, runsIn: runsIn, replies: true,
              reply: replyToEntry)
          }
        }
        HStack {
          ConversationMessageTime(date: entry.messageDate, calendar: calendar)
          Spacer()
          if canReply {
            Button("Reply", systemImage: "arrowshape.turn.up.left") { reply(entry, text) }
              .labelStyle(.iconOnly)
              .foregroundStyle(palette.secondaryText)
              .frame(minWidth: 44, minHeight: 44)
          }
        }
      }
    case .tool(let symbol, let title, let detail, let running, let failed):
      HStack(spacing: 8) {
        Image(systemName: symbol)
          .foregroundStyle(failed ? palette.failure : palette.secondaryText)
          .frame(width: 18)
        Text(verbatim: title).lineLimit(1)
        if let detail {
          Text(verbatim: detail).foregroundStyle(palette.secondaryText).lineLimit(1)
        }
        Spacer(minLength: 0)
        if running { ProgressView().controlSize(.mini) }
      }
      .font(.footnote)
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(palette.raised, in: .rect(cornerRadius: 10))
    case .notice(let notice):
      Group {
        switch notice {
        case .interrupted: Text("Interrupted")
        case .compacted: Text("Conversation summarized")
        case .shell(let command): Text(verbatim: "$ \(command)")
        case .error(let text): Text(verbatim: text)
        }
      }
      .font(.caption)
      .foregroundStyle(palette.secondaryText)
      .frame(maxWidth: .infinity)
    }
  }

  static func markdown(_ text: String) -> AttributedString {
    (try? AttributedString(
      markdown: text,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
  }
}

/// A message Polyvibe or the session's coordinator sent it, folded under who wrote it — and,
/// for Polyvibe's news, the sessions it is about —, as on the Mac. Unfolded, what the agent
/// read, in English as it read it.
private struct RelayedRow: View {
  let relayed: RemoteRelayed
  @State private var isExpanded = false
  @Environment(\.conversationPalette) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation(.snappy) { isExpanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
          Image(
            systemName: relayed.coordinator == nil
              ? "bell" : "point.3.connected.trianglepath.dotted")
          summary
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
        }
        .font(.footnote)
        .foregroundStyle(palette.secondaryText)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(isExpanded ? Text("expanded") : Text("collapsed"))
      if isExpanded {
        HStack(alignment: .top, spacing: 10) {
          Capsule().fill(palette.secondaryText.opacity(0.3)).frame(width: 2)
          VStack(alignment: .leading, spacing: 10) {
            // Polyvibe's news is escaped prose; a coordinator's Markdown is kept as written.
            let body = relayed.coordinator == nil ? Self.bulleted(relayed.body) : relayed.body
            let segments = RemoteMarkdown.segments(body)
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
              switch segment {
              case .prose(let prose):
                Text(EntryView.markdown(prose))
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .textSelection(.enabled)
              case .code(let language, let code):
                CodeBlock(language: language, code: code, runsIn: nil)
              }
            }
          }
          .font(.subheadline)
          .opacity(0.85)
        }
        .padding(.leading, 18)
      }
    }
  }

  /// Who wrote it, and the sessions Polyvibe's news is about.
  private var summary: Text {
    guard let coordinator = relayed.coordinator else {
      var line = AttributedString("Polyvibe")
      line.inlinePresentationIntent = .stronglyEmphasized
      if !relayed.children.isEmpty {
        line += AttributedString(" · " + relayed.children.joined(separator: ", "))
      }
      return Text(line)
    }
    return Text("Coordinator “\(coordinator)”").fontWeight(.semibold)
  }

  /// Its list marks as bullets: the phone reads Markdown within a line only.
  static func bulleted(_ body: String) -> String {
    body.split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.hasPrefix("- ") ? "• " + $0.dropFirst(2) : String($0) }
      .joined(separator: "\n")
  }
}

/// A code block of the agent's answer (#548), as on the Mac: its language, a Copy button, a Run
/// button for a command opening on `!`, and the code scrolled rather than wrapped.
private struct CodeBlock: View {
  let language: String?
  let code: String
  let runsIn: String?
  /// An agent's block, whose passages can be replied to (#633): drawn by the same text view
  /// whether a reply can be made now or not, so that a selection survives the change.
  var replies = false
  var reply: ((String) -> Void)?
  @Environment(RemoteChannel.self) private var channel
  @Environment(\.conversationPalette) private var palette
  @State private var copied = false
  /// Run tapped a moment ago: a second tap would run the command twice.
  @State private var ran = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 16) {
        Text(verbatim: language ?? "")
        Spacer(minLength: 0)
        if let runsIn, let prompt = RemoteMarkdown.shellPrompt(in: code) {
          Button("Run", systemImage: ran ? "checkmark" : "play") {
            channel.send(prompt, to: runsIn)
            ran = true
            Task {
              try? await Task.sleep(for: .seconds(2))
              ran = false
            }
          }
          .disabled(ran)
        }
        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
          UIPasteboard.general.string = code
          copied = true
        }
      }
      .font(.caption)
      .foregroundStyle(palette.secondaryText)
      .tint(palette.secondaryText)
      .buttonStyle(.borderless)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      Divider()
      ScrollView(.horizontal) {
        if replies {
          ReplySelectableText(
            text: AttributedString(code), color: UIColor(palette.text), code: true, reply: reply
          )
          .fixedSize().padding(12)
        } else {
          Text(verbatim: code)
            .font(.footnote.monospaced())
            .foregroundStyle(palette.text)
            .textSelection(.enabled)
            .fixedSize()
            .padding(12)
        }
      }
    }
    .background(palette.raised, in: .rect(cornerRadius: 12))
    .onChange(of: code) { copied = false }
  }
}

/// The files of a message: the pictures of its images, a chip for the rest.
private struct AttachmentStrip: View {
  let attachments: [RemoteAttachment]
  @Environment(RemoteChannel.self) private var channel
  @State private var shown: UIImage?

  var body: some View {
    HStack(spacing: 6) {
      ForEach(attachments) { attachment in
        if attachment.isImage, let path = attachment.path {
          Group {
            if let image = channel.attachmentImage(path) {
              Button {
                shown = image
              } label: {
                Image(uiImage: image)
                  .resizable()
                  .scaledToFill()
              }
              .buttonStyle(.plain)
            } else {
              Color(.secondarySystemBackground).overlay { ProgressView() }
            }
          }
          .frame(width: 140, height: 140)
          .clipShape(.rect(cornerRadius: 14))
          .accessibilityLabel(attachment.name)
        } else {
          Label(attachment.name, systemImage: attachment.isImage ? "photo" : "doc")
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemBackground), in: Capsule())
        }
      }
    }
    .fullScreenCover(item: $shown.identified) { item in
      ZoomedImage(image: item.image)
    }
  }
}

/// An image whole, on black, closed with a tap.
private struct ZoomedImage: View {
  let image: UIImage
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Image(uiImage: image)
      .resizable()
      .scaledToFit()
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.black)
      .onTapGesture { dismiss() }
      .accessibilityAddTraits(.isButton)
      .accessibilityLabel("Close the Image")
  }
}

private struct IdentifiedImage: Identifiable {
  let image: UIImage
  var id: ObjectIdentifier { ObjectIdentifier(image) }
}

extension Binding where Value == UIImage? {
  fileprivate var identified: Binding<IdentifiedImage?> {
    Binding<IdentifiedImage?>(
      get: { wrappedValue.map(IdentifiedImage.init) }, set: { wrappedValue = $0?.image })
  }
}

/// A permission or questions, answered here as on the Mac: one answer per question, sent together.
private struct RequestCard: View {
  let request: RemoteRequest
  let sessionID: String
  /// Past it, several questions fold up, one open at a time, and scroll if need be.
  let maxHeight: CGFloat
  @Environment(RemoteChannel.self) private var channel
  /// The choices taken and the words typed, by question.
  @State private var selections: [Int: Set<String>] = [:]
  @State private var texts: [Int: String] = [:]
  /// The question unfolded when they fold up: the first unanswered one unless the user picks.
  @State private var opened: Int?
  /// The questions' height, all open: measured off screen, so the card folds before it overflows.
  @State private var openHeight: CGFloat = 0

  private var isFolded: Bool { isSeveral && openHeight > maxHeight }

  private var questions: [RemoteQuestion] { request.shownQuestions }
  private var isSeveral: Bool { questions.count > 1 }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label {
        Group {
          if isSeveral || request.title.isEmpty {
            Text(request.kind == .permission ? "Allow this command?" : "The agent asks you")
          } else {
            Text(verbatim: request.title)
          }
        }
        .font(.subheadline.weight(.semibold))
      } icon: {
        Image(systemName: request.kind == .permission ? "checkmark.shield" : "questionmark.bubble")
      }
      .foregroundStyle(.orange)
      if !isSeveral, let subject = request.subject {
        Text(verbatim: subject)
          .font(.footnote.monospaced())
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10))
      }
      if request.kind == .permission {
        ForEach(request.choices) { choice in
          Button(role: choice.isDestructive ? .destructive : nil) {
            channel.answer(request, in: sessionID, choiceIDs: [choice.id], text: nil)
          } label: {
            Text(Self.label(of: choice)).frame(maxWidth: .infinity, minHeight: 30)
          }
          .buttonStyle(
            choice.id == "allowOnce" ? AnyButtonStyle(.glassProminent) : AnyButtonStyle(.glass))
        }
      } else {
        if isFolded {
          ScrollView { questionList(folded: true) }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: maxHeight)
        } else if isSeveral {
          questionList(folded: false)
        } else if let question = questions.first {
          choices(of: question, at: 0)
        }
        Button {
          channel.answer(request, in: sessionID, answers: answers)
        } label: {
          Text(isSeveral ? "Send Answers" : "Answer").frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.glassProminent)
        .disabled(!answers.allSatisfy(\.isGiven))
      }
    }
    .padding(14)
    .background {
      if isSeveral {
        questionList(folded: false)
          .fixedSize(horizontal: false, vertical: true)
          .padding(14)
          .hidden()
          .onGeometryChange(for: CGFloat.self, of: \.size.height) { openHeight = $0 }
      }
    }
    .glassEffect(.regular.tint(.orange.opacity(0.12)), in: .rect(cornerRadius: 20))
    .onChange(of: request.id) { _, _ in
      selections = [:]
      texts = [:]
      opened = nil
    }
  }

  /// Every question open, or folded up to its title and answer, all but one.
  private func questionList(folded: Bool) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
        if index > 0 { Divider() }
        let isOpen = !folded || index == openedIndex
        if folded {
          Button {
            withAnimation(.snappy) { opened = index }
          } label: {
            HStack(alignment: .top) {
              heading(of: question, at: index, isOpen: isOpen)
              Spacer(minLength: 0)
              Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        } else {
          heading(of: question, at: index, isOpen: true)
        }
        if isOpen { choices(of: question, at: index) }
      }
    }
  }

  /// A question's header and title, and its answer once folded.
  private func heading(of question: RemoteQuestion, at index: Int, isOpen: Bool) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      if let header = question.header, !header.isEmpty {
        Text(verbatim: header).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      }
      Text(verbatim: question.title).font(.subheadline.weight(.semibold))
      if !isOpen, let summary = summary(of: question, at: index) {
        Text(verbatim: summary).font(.caption).foregroundStyle(.tint).lineLimit(1)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }

  private var openedIndex: Int {
    opened ?? answers.firstIndex { !$0.isGiven } ?? 0
  }

  /// What a folded question was answered: its choices' labels, or the words typed.
  private func summary(of question: RemoteQuestion, at index: Int) -> String? {
    if let text = texts[index], !text.isEmpty { return text }
    let chosen = selections[index] ?? []
    let labels = question.choices.filter { chosen.contains($0.id) }.map(\.label)
    return labels.isEmpty ? nil : labels.formatted(.list(type: .and))
  }

  @ViewBuilder
  private func choices(of question: RemoteQuestion, at index: Int) -> some View {
    let selection = selections[index] ?? []
    ForEach(question.choices) { choice in
      Button {
        toggle(choice.id, of: question, at: index)
      } label: {
        HStack(alignment: .top, spacing: 10) {
          Image(systemName: Self.symbol(chosen: selection.contains(choice.id), of: question))
            .foregroundStyle(.tint)
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: choice.label).font(.subheadline.weight(.semibold))
            if let detail = choice.detail {
              Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
            }
          }
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(selection.contains(choice.id) ? .isSelected : [])
    }
    // A question of several choices has no field on the Mac's dialog: words would not reach it.
    if question.allowsText, !question.allowsSeveral {
      TextField(
        "Another answer…",
        text: Binding(get: { texts[index] ?? "" }, set: { texts[index] = $0 })
      )
      .textFieldStyle(.roundedBorder)
    }
  }

  /// Rounds for a single choice, boxes for several, as on the Mac.
  static func symbol(chosen: Bool, of question: RemoteQuestion) -> String {
    switch (question.allowsSeveral, chosen) {
    case (true, true): "checkmark.square.fill"
    case (true, false): "square"
    case (false, true): "checkmark.circle.fill"
    case (false, false): "circle"
    }
  }

  /// One per question, in order.
  private var answers: [RemoteAnswer] {
    questions.indices.map { index in
      let text = texts[index] ?? ""
      return RemoteAnswer(
        choiceIDs: Array(selections[index] ?? []).sorted(), text: text.isEmpty ? nil : text)
    }
  }

  /// A permission's choices come unlabelled: said here, in the phone's language.
  static func label(of choice: RemoteChoice) -> String {
    switch choice.id {
    case "allowOnce": String(localized: "Allow")
    case "allowAlways": String(localized: "Always Allow")
    case "deny": String(localized: "Deny")
    default: choice.label
    }
  }

  private func toggle(_ id: String, of question: RemoteQuestion, at index: Int) {
    var selection = selections[index] ?? []
    if question.allowsSeveral {
      if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    } else {
      selection = [id]
    }
    selections[index] = selection
    // A single choice answers its question: the next unanswered one unfolds.
    if !question.allowsSeveral, opened == index || opened == nil {
      withAnimation(.snappy) {
        opened = answers.indices.first { $0 != index && !answers[$0].isGiven } ?? index
      }
    }
  }
}

/// Either glass style, picked at run time.
private struct AnyButtonStyle: PrimitiveButtonStyle {
  private let make: (Configuration) -> AnyView

  init(_ style: some PrimitiveButtonStyle) {
    make = { AnyView(style.makeBody(configuration: $0)) }
  }

  func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

/// What the agent does, over the field, and the way to interrupt it: the Mac's line, word for
/// word.
private struct WorkingLine: View {
  let agent: String
  let tool: String?
  let interrupt: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      Group {
        if let tool {
          Text("\(agent) is running \(tool)…")
        } else {
          Text("\(agent) is writing…")
        }
      }
      .lineLimit(1)
      .truncationMode(.middle)
      Spacer()
      Button(action: interrupt) {
        Label("Interrupt", systemImage: "stop.fill")
          .labelStyle(.titleAndIcon)
          .font(.footnote.weight(.semibold))
      }
      .buttonStyle(.glass)
      .accessibilityLabel("Interrupt the Agent")
    }
    .font(.footnote)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 16)
  }
}

private struct TypingDots: View {
  var body: some View {
    HStack(spacing: 4) {
      ForEach(0..<3) { index in
        Circle()
          .fill(.secondary)
          .frame(width: 7, height: 7)
          .opacity(1 - Double(index) * 0.3)
      }
    }
    .accessibilityLabel("The agent is working")
  }
}

/// The colours of a conversation, from its theme or the system's.
struct ConversationPalette {
  var background: Color
  var raised: Color
  var text: Color
  var secondaryText: Color
  var accent: Color
  var bubble: Color
  var bubbleText: Color
  var failure: Color
  var fontDesign: Font.Design

  static let system = ConversationPalette(
    background: Color(.systemBackground), raised: Color(.secondarySystemBackground),
    text: .primary, secondaryText: .secondary, accent: .accentColor, bubble: .accentColor,
    bubbleText: .white, failure: .red, fontDesign: .default)

  init(
    background: Color, raised: Color, text: Color, secondaryText: Color, accent: Color,
    bubble: Color, bubbleText: Color, failure: Color, fontDesign: Font.Design
  ) {
    self.background = background
    self.raised = raised
    self.text = text
    self.secondaryText = secondaryText
    self.accent = accent
    self.bubble = bubble
    self.bubbleText = bubbleText
    self.failure = failure
    self.fontDesign = fontDesign
  }

  init(_ theme: RemotePalette, font: String) {
    func color(_ hex: String, _ fallback: Color) -> Color { Color(hex: hex) ?? fallback }
    self.init(
      background: color(theme.background, Color(.systemBackground)),
      raised: color(theme.raised, Color(.secondarySystemBackground)),
      text: color(theme.text, .primary), secondaryText: color(theme.secondaryText, .secondary),
      accent: color(theme.accent, .accentColor), bubble: color(theme.bubble, .accentColor),
      bubbleText: color(theme.bubbleText, .white), failure: color(theme.failure, .red),
      fontDesign: font == "serif" ? .serif : font == "monospaced" ? .monospaced : .default)
  }
}

extension EnvironmentValues {
  @Entry var conversationPalette = ConversationPalette.system
}
