#if os(Linux) || os(Windows)
  import Foundation
  import VibeBrowser
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

  /// The web view's run for the interface proof (#506): `POLYVIBE_WEB_PROOF=<address>` has the
  /// window open the pages of `Scripts/ci/web-pages.py` served there, in the tabs a person would
  /// use, and `POLYVIBE_WEB_REPORT=<file>` receives what happened. What a person does in the page —
  /// pressing its sign-in button — is typed from outside, when the report says `waiting`.
  /// Nothing happens without the variables.
  @MainActor
  final class WebProof {
    /// What the window shows of the web view at a width.
    private struct Layout: Encodable {
      var arrangement: String
      var room: Double?
      var choiceShown: Bool
      var pageOnScreen: Bool
      /// The page's own width, as its scripts read it.
      var pageWidth: Double?
      /// How far it goes past the window's right side.
      var overflow: Double?
    }

    private struct Content: Encodable {
      /// What is waited for from outside: a key pressed, a screenshot taken.
      var waiting: String?
      var missing: String?
      var addresses: [String] = []
      var cookieBefore: String?
      var cookieAfter: String?
      var otherProjectCookie: String?
      var tabs = 0
      var listedTabs: [String] = []
      var popupTabs = 0
      var signedIn: String?
      var tabsAfterSignIn = 0
      var pageBack = false
      var narrowWeb: Layout?
      var narrowSession: Layout?
      var wide: Layout?
      /// What the window's button of the web view says (#918), as the panel closes and opens.
      var button: [String] = []
      var questions: [String] = []
      var captures: [String] = []
      var pictureBytes = 0
      var console: [String] = []
      var problems: [String] = []
      var done = false
    }

    private let base: URL
    private let report: URL
    private var content = Content()

    init?(environment: [String: String]) {
      guard let base = environment["POLYVIBE_WEB_PROOF"].flatMap(URL.init(string:)),
        let path = environment["POLYVIBE_WEB_REPORT"], !path.isEmpty
      else { return nil }
      self.base = base
      report = URL(fileURLWithPath: path)
    }

    func run(panel: WebPanel) {
      Task {
        await drive(panel)
        content.waiting = nil
        content.done = true
        write()
      }
    }

    private func drive(_ panel: WebPanel) async {
      let desktop = panel.desktop
      let model = desktop.model
      let sessions = model.sessions.filter { $0.status != .archived }
      // The one with a repository, whose project has a profile of its own; then the other.
      guard let first = sessions.first(where: { !$0.repositories.isEmpty }),
        let other = sessions.first(where: { $0.repositories.isEmpty })
      else { return fail("two sessions, one of them in a project") }
      model.select(first.id)
      let browser = desktop.workspace.browser(for: first.id)
      // The tabs of an earlier launch are put back once read.
      try? await Task.sleep(for: .seconds(1))

      let tab = desktop.workspace.open(page("one"), in: first.id, openedBy: .user)
      if desktop.engine.missing != nil {
        content.missing = desktop.content.notice.map { "\($0.title) — \($0.command ?? "")" }
        content.waiting = "missing"
        write()
        // Time for a screenshot.
        try? await Task.sleep(for: .seconds(3))
        return
      }
      // The web view's own processes start with it: long on a machine that never ran them.
      guard await loaded(tab, "one", seconds: 60) else { return fail("the first page") }
      content.cookieBefore = await text(tab, "document.cookie")
      _ = await text(tab, "document.cookie = 'proof=kept; max-age=86400; path=/'")
      content.cookieAfter = await text(tab, "document.cookie")

      // Navigate, back, forward, as the panel's address field and buttons do.
      desktop.go(to: page("two").absoluteString)
      guard await loaded(tab, "two") else { return fail("the second page") }
      await until("back is offered") { desktop.content.canGoBack }
      desktop.perform(.back)
      guard await loaded(tab, "one") else { return fail("back") }
      await until("forward is offered") { desktop.content.canGoForward }
      desktop.perform(.forward)
      guard await loaded(tab, "two") else { return fail("forward") }

      // Several tabs, and the list of them.
      if !desktop.content.showsTabs { desktop.perform(.toggleTabs) }
      let sign = desktop.workspace.open(page("sign-in"), in: first.id, openedBy: .user)
      guard await loaded(sign, "sign-in") else { return fail("the sign-in page") }
      content.tabs = browser.allTabs.count
      content.listedTabs = desktop.content.rows.map(\.title)
      content.pictureBytes = (try? await sign.page?.capture().count) ?? 0

      // Sign in with another site: its window opens as a tab, answers the page and closes itself.
      let before = browser.allTabs.count
      try? await Task.sleep(for: .seconds(1))
      panel.holder.focus(sign.page)
      content.waiting = "return"
      write()
      await until("the sign-in window opens", seconds: 25) { browser.allTabs.count > before }
      content.popupTabs = browser.allTabs.count - before
      content.waiting = nil
      write()
      await until("the page is signed in") { sign.title.contains("signed-in") }
      content.signedIn = sign.title
      await until("the sign-in window closes") { browser.allTabs.count == before }
      content.tabsAfterSignIn = browser.allTabs.count

      // Side by side whatever the screen's size: in turn, the button swaps and closes nothing.
      if desktop.arrangement != .beside {
        content.waiting = "wide"
        write()
        await until("there is room for both") { desktop.arrangement == .beside }
        content.waiting = nil
        write()
      }

      // The panel closed, then opened again: the page is back in it.
      // Its tab is brought to the front: a window that closes leaves it to the tab after.
      browser.activate(sign.id)
      model.toggleWebView()
      await until("the panel closes") { !desktop.content.isShown }
      try? await Task.sleep(for: .seconds(1))
      content.button.append(WebViewButton.titleForProof)
      model.toggleWebView()
      await until("the page is back with the panel") { sign.page?.isOnScreen == true }
      content.pageBack = sign.page?.isOnScreen == true
      content.button.append(WebViewButton.titleForProof)

      await agentOpens(desktop, in: first.id, back: sign)

      await narrowThenWide(panel, tab: sign)

      // The microphone, then the camera: each asked over the page, then given.
      for kind in ["audio", "video"] {
        let media = desktop.workspace.open(page("media-\(kind)"), in: first.id, openedBy: .user)
        await until("\(kind) is asked") { desktop.content.question != nil }
        guard let question = desktop.content.question else { continue }
        content.questions.append(question.text)
        content.waiting = "question-\(kind)"
        write()
        try? await Task.sleep(for: .seconds(3))
        content.waiting = nil
        desktop.answer(question.id, with: .allowOnce)
        await until("\(kind) is given") { media.title.hasPrefix("capture") }
        content.captures.append(media.title)
        content.console += media.console.entries.map(\.text)
      }

      // The tab in front is the one put back at the next launch: not one that asks at once.
      browser.activate(tab.id)
      // Another project does not have the cookie.
      model.select(other.id)
      let elsewhere = desktop.workspace.open(page("one"), in: other.id, openedBy: .user)
      guard await loaded(elsewhere, "one") else { return fail("the other project's page") }
      content.otherProjectCookie = await text(elsewhere, "document.cookie")
      // Cookies are written to the disk a little after they are set.
      try? await Task.sleep(for: .seconds(2))
    }

    /// A page an agent opens brings the closed panel back, and the window's button says so (#918).
    private func agentOpens(
      _ desktop: DesktopWebPanel, in id: SessionID, back tab: BrowserTabModel
    ) async {
      let model = desktop.model
      model.toggleWebView()
      await until("the panel closes again") { !desktop.content.isShown }
      let opened = desktop.workspace.open(page("two"), in: id, openedBy: .agent)
      await until("the agent's page opens the panel") { desktop.content.isShown }
      try? await Task.sleep(for: .seconds(1))
      content.button.append(WebViewButton.titleForProof)
      desktop.workspace.close(opened.id, in: id)
      desktop.workspace.browser(for: id).activate(tab.id)
      await until("the page is in front again") { tab.page?.isOnScreen == true }
    }

    /// The window made too narrow for both, then wide again, by the script that waits for it: the
    /// session and the web view take turns, then are side by side.
    private func narrowThenWide(_ panel: WebPanel, tab: BrowserTabModel) async {
      let desktop = panel.desktop
      desktop.show(web: true)
      content.waiting = "narrow"
      write()
      await until("they take turns") {
        desktop.arrangement == .inTurn(showsWeb: true) && desktop.roomWidth ?? 0 <= 720
      }
      content.narrowWeb = await layout("narrow-web", panel, tab)
      desktop.show(web: false)
      content.narrowSession = await layout("narrow-session", panel, tab)
      desktop.show(web: true)
      content.waiting = "wide"
      write()
      await until("they are side by side") { desktop.arrangement == .beside }
      content.wide = await layout("wide-web", panel, tab)
    }

    /// What is on screen once laid out, with the time of a screenshot of that name.
    private func layout(_ name: String, _ panel: WebPanel, _ tab: BrowserTabModel) async -> Layout {
      try? await Task.sleep(for: .seconds(1))
      content.waiting = name
      write()
      try? await Task.sleep(for: .seconds(2))
      let isOnScreen = tab.page?.isOnScreen == true
      let shown = Layout(
        arrangement: String(describing: panel.desktop.arrangement), room: panel.desktop.roomWidth,
        choiceShown: panel.isChoiceShown, pageOnScreen: isOnScreen,
        pageWidth: isOnScreen ? await text(tab, "String(innerWidth)").flatMap(Double.init) : nil,
        overflow: isOnScreen ? panel.holder.overflow : nil)
      content.waiting = nil
      write()
      return shown
    }

    private func page(_ name: String) -> URL { base.appendingPathComponent(name) }

    private func fail(_ what: String) {
      content.problems.append(what)
    }

    /// The page of that name in the tab, told by its address and its title: `<name> …`.
    private func loaded(
      _ tab: BrowserTabModel, _ name: String, seconds: Double = 15
    ) async -> Bool {
      let done = await until("\(name) is loaded", seconds: seconds) {
        tab.url.lastPathComponent == name && !tab.isLoading && tab.title.hasPrefix(name)
      }
      content.addresses.append(tab.url.lastPathComponent)
      if let failure = tab.failure { content.problems.append("\(name): \(failure)") }
      write()
      return done
    }

    @discardableResult
    private func until(
      _ what: String, seconds: Double = 15, _ condition: @MainActor () -> Bool
    ) async -> Bool {
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(seconds)
      while !condition() {
        guard clock.now < deadline else {
          content.problems.append("not in time: \(what)")
          write()
          return false
        }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return true
    }

    private func text(_ tab: BrowserTabModel, _ script: String) async -> String? {
      do {
        return try await tab.page?.evaluate(script, in: .page).map { "\($0)" }
      } catch {
        content.problems.append("\(script): \(error)")
        return nil
      }
    }

    private func write() {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      guard let data = try? encoder.encode(content) else { return }
      ProofReport.write(data, step: content.waiting ?? "web", to: report)
    }
  }
#endif
