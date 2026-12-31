#if os(Linux) || os(Windows)
  import Foundation
  @_spi(Backends) import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  /// The measures every screen shares (#881): Windows 11's on Windows, GNOME's on Linux.
  enum Look {
    /// Between a control and the words it goes with.
    static let small = 8
    static let medium = 12
    static let large = 24
    /// The side of a button with an icon alone, inside a row or a tab.
    static let rowButton = 26
    #if os(Windows)
      static let pageMargin = 32
      /// One card per setting, a hair apart.
      static let rowSpacing = 4
      static let rowPadding = (horizontal: 16, vertical: 13)
      /// From a button's edge to its icon.
      static let buttonInset = 12
      /// A button's own.
      static let chosenRowRadius = 4
      static let cardRadius = 4
      /// The side of a toolbar's button.
      static let toolButton = 32
      static let sidebarWidth = 280
      static let settingsSidebarWidth = 260
      static let settingsSize = (width: 960, height: 760)
      static let pageWidth = 1_000.0
    #else
      static let pageMargin = 24
      /// The settings of a group share a card, a hairline between them.
      static let rowSpacing = 0
      static let rowPadding = (horizontal: 14, vertical: 11)
      static let buttonInset = 16
      static let chosenRowRadius = 9
      static let cardRadius = 12
      static let toolButton = 34
      static let sidebarWidth = 280
      static let settingsSidebarWidth = 240
      static let settingsSize = (width: 960, height: 760)
      static let pageWidth = 720.0
    #endif
  }

  /// The sizes of the text: Windows 11's type ramp, GNOME's typography — SwiftCrossUI's own are the
  /// Mac's, too small for either.
  struct TextRole: Sendable {
    let font: Font

    #if os(Windows)
      static let body = TextRole(font: .system(size: 14))
      static let caption = TextRole(font: .system(size: 12))
      static let headline = TextRole(font: .system(size: 14).weight(.semibold))
      static let title2 = TextRole(font: .system(size: 20).weight(.semibold))
      static let title = TextRole(font: .system(size: 28).weight(.semibold))
    #else
      // 11 points at 96 dots per inch, and the scale of libadwaita's styles.
      static let body = TextRole(font: .system(size: 14.67))
      static let caption = TextRole(font: .system(size: 12))
      static let headline = TextRole(font: .system(size: 14.67).weight(.bold))
      static let title2 = TextRole(font: .system(size: 20).weight(.bold))
      static let title = TextRole(font: .system(size: 26).weight(.heavy))
    #endif

    static func scaled(_ style: Font.TextStyle, design: Font.Design) -> TextRole {
      TextRole(font: .system(style, design: design))
    }

    static func fixed(size: Double, design: Font.Design) -> TextRole {
      TextRole(font: .system(size: size, design: design))
    }
  }

  /// What a native view shows now. SwiftCrossUI keeps the first value of a representable: what
  /// changes in it is read here, at each update.
  @MainActor
  final class Latest<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
  }

  enum SymbolTone: Hashable, Sendable {
    case primary, secondary, accent, warning
    /// On the accent colour.
    case onAccent
    /// On a colour of the user's: a session's badge.
    case white
  }

  struct SymbolAppearance: Equatable {
    var symbol: Symbol
    var size: Double
    var tone: SymbolTone
  }

  /// An icon beside a text that says the same: a screen reader is not told of it.
  struct SymbolView: View {
    @State private var latest: Latest<SymbolAppearance>
    private let appearance: SymbolAppearance

    init(_ symbol: Symbol, size: Double = 16, tone: SymbolTone = .primary) {
      appearance = SymbolAppearance(symbol: symbol, size: size, tone: tone)
      _latest = State(
        wrappedValue: Latest(SymbolAppearance(symbol: symbol, size: size, tone: tone)))
    }

    var body: some View {
      let _ = latest.value = appearance
      NativeSymbol(latest: latest)
    }
  }

  /// What is drawn behind a view, as large as it.
  enum SurfaceKind: Equatable {
    case fill(DesktopSurface)
    /// A rounded box with a hairline around it.
    case card
    case stroke
  }

  struct Surface: View {
    @State private var kind: Latest<SurfaceKind>

    init(_ kind: SurfaceKind) { _kind = State(wrappedValue: Latest(kind)) }

    var body: some View { NativeSurface(kind: kind) }
  }

  extension View {
    func surface(_ surface: DesktopSurface) -> some View { background(Surface(.fill(surface))) }
    func card() -> some View { background(Surface(.card)) }
  }

  /// A button as wide as it is offered. SwiftCrossUI offers an endless width to learn how far a view
  /// can grow, and its button stops the program on it: it measures itself with none instead.
  struct FiniteWidth<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: Content { return content }

    func computeLayout<Backend: BaseAppBackend>(
      _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
      environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
      let isEndless = proposedSize.width == .infinity
      var result = defaultComputeLayout(
        widget, children: children,
        proposedSize: isEndless ? ProposedViewSize(nil, proposedSize.height) : proposedSize,
        environment: environment, backend: backend)
      if isEndless { result.size.width = .infinity }
      return result
    }
  }

  /// As tall as its content, up to a height past which the content scrolls.
  struct UpToHeight<Content: View>: View {
    private let most: Double
    private let content: Content

    init(_ most: Double, @ViewBuilder content: () -> Content) {
      self.most = most
      self.content = content()
    }

    var body: Content { return content }

    func computeLayout<Backend: BaseAppBackend>(
      _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
      environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
      func layout(_ height: Double?) -> ViewLayoutResult {
        defaultComputeLayout(
          widget, children: children, proposedSize: ProposedViewSize(proposedSize.width, height),
          environment: environment, backend: backend)
      }
      let whole = layout(nil)
      return whole.size.height > most ? layout(most) : whole
    }
  }

  /// A command, a path, a mockup: the terminal's letters, in a box of their own.
  struct CodeBox: View {
    let text: String

    var body: some View {
      CodeText(text)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.chosenRow)
        .cornerRadius(6)
    }
  }

  /// A choice in a list of them, across the whole list: its icon, its name, what is said of it, and
  /// a check when it is the one made.
  struct ChoiceRow: View {
    let title: String
    let detail: String
    let symbol: Symbol
    let isSelected: Bool
    var isFailing = false
    let select: @MainActor @Sendable () -> Void

    var body: some View {
      let (title, detail, symbol) = (title, detail, symbol)
      let (isSelected, isFailing) = (isSelected, isFailing)
      FiniteWidth {
        SwiftCrossUI.Button(action: select) {
          HStack(spacing: Look.medium) {
            SymbolView(symbol, tone: isSelected ? .accent : .secondary)
            Text(title).lineLimit(1)
            Text(detail).font(.ui(.caption)).lineLimit(1)
              .foregroundColor(isFailing ? .errorText : .secondaryText)
            Spacer()
            if isSelected { SymbolView(.done, size: 14, tone: .accent) }
          }
          .frame(maxWidth: .infinity, minHeight: 22)
        }
        .inspect([.onCreate, .afterUpdate]) { button in
          NativeLook.apply(.subtle, to: button)
          NativeAccessibility.setLabel(
            SpokenState.selected(
              [title, detail].filter { !$0.isEmpty }.joined(separator: ", "), isSelected),
            of: button)
        }
        .background(isSelected ? Color.chosenRow : Color.clear)
        .cornerRadius(Look.chosenRowRadius)
      }
    }
  }

  /// A session's badge: its picture, else its symbol or the first letter of its name on its colour.
  struct SessionBadge: View {
    let line: SidebarSessionRow
    let icon: URL?
    var size = 32

    var body: some View {
      if let icon {
        Image(icon).resizable().aspectRatio(contentMode: .fit)
          .frame(width: Double(size), height: Double(size))
      } else {
        ZStack {
          RoundedRectangle(cornerRadius: Double(size) / 4).fill(Self.color(line.colorHex))
          if let symbol = Symbol(session: line.symbolName) {
            SymbolView(symbol, size: Double(size) / 2, tone: .white)
          } else {
            #if os(Linux)
              Monogram(letter: line.monogram)
            #else
              Text(line.monogram).font(.ui(.headline)).foregroundColor(.white)
            #endif
          }
        }
        .frame(width: Double(size), height: Double(size))
      }
    }

    private static func color(_ hex: String) -> Color {
      let color = ThemeColor(hex: hex) ?? ThemeColor(red: 0.4, green: 0.4, blue: 0.4)
      return Color(red: color.red, green: color.green, blue: color.blue)
    }
  }

  /// A hairline, across what it separates.
  struct Hairline: View {
    var body: some View {
      Surface(.stroke).frame(maxWidth: .infinity).frame(height: 1)
    }
  }

  /// A hairline between two views side by side.
  struct VerticalHairline: View {
    var body: some View {
      Surface(.stroke).frame(maxHeight: .infinity).frame(width: 1)
    }
  }

  /// A button with an icon, as small as it is told: a toolbar's, a row's, a tab's. Bare until the
  /// pointer is over it; its name is its tooltip and what a screen reader says.
  struct IconButton: View {
    let name: String
    let symbol: Symbol
    var side = Look.toolButton
    /// Beside the icon: a count.
    var text = ""
    /// Something new is behind it.
    var isMarked = false
    var isOn = false
    var spoken: String?
    let action: @MainActor @Sendable () -> Void

    var body: some View {
      let (text, isMarked, isOn, symbol) = (text, isMarked, isOn, symbol)
      let (side, iconSize) = (Double(side), side > Look.rowButton ? 16.0 : 12.0)
      let hasWords = !text.isEmpty || isMarked
      let label = spoken ?? name
      SwiftCrossUI.Button(action: action) {
        HStack(spacing: 6) {
          SymbolView(symbol, size: iconSize, tone: isOn ? .accent : .primary)
          if !text.isEmpty { Text(text).font(.ui(.caption)) }
          if isMarked { NewMark() }
        }
        .padding(.horizontal, hasWords ? 8 : 0)
        .frame(minWidth: side, minHeight: side)
        .fillsBareButton()
      }
      .inspect([.onCreate, .afterUpdate]) { button in
        NativeLook.makeBare(button)
        NativeAccessibility.setLabel(label, of: button)
      }
      .bareButton()
      // Its own width, whatever is left in the row.
      .fixedSize()
      .help(name)
    }
  }

  extension View {
    /// The content of a button without a margin, up to its edges. On Windows SwiftCrossUI's plain
    /// style ends the application (`ResourceDictionary` refuses its colours, 0x800F0902): the button
    /// stays an ordinary one, and what SwiftCrossUI adds around the content, WinUI's padding and
    /// border, is taken back here.
    func fillsBareButton() -> some View {
      #if os(Windows)
        padding(EdgeInsets(top: -6, bottom: -7, leading: -12, trailing: -12))
      #else
        self
      #endif
    }

    /// With `fillsBareButton` inside, and `NativeLook.makeBare`.
    func bareButton() -> some View {
      #if os(Windows)
        self
      #else
        buttonStyle(.plain)
      #endif
    }
  }

  /// The dot of what the user has not seen.
  struct NewMark: View {
    var body: some View { Circle().fill(.accentText).frame(width: 6, height: 6) }
  }

  extension Menu {
    /// The menu's button shows an icon alone, in a square. SwiftCrossUI's holds a text only: it is
    /// replaced at each update, once SwiftCrossUI has written its own.
    @MainActor
    func icon(_ symbol: Symbol = .more, side: Int = Look.toolButton, name: String) -> some View {
      _buttonWidth(side)
        .inspect([.onCreate, .afterUpdate]) {
          NativeLook.makeIcon(symbol, side: side, name: name, firstButtonIn: $0)
        }
        .fixedSize()
        // SwiftCrossUI gives the button the height of a text: a row holding it grew.
        .frame(width: Double(side), height: Double(side))
        .help(name)
    }
  }

  enum ButtonLook: Sendable {
    case standard
    /// The one action a screen is there for.
    case accent
    /// Bare until the pointer is over it: a toolbar's, a sidebar's.
    case subtle
  }

  /// A button with an icon, with or without its title: without, the title is its tooltip and what a
  /// screen reader says.
  struct SymbolButton: View {
    let title: String
    let symbol: Symbol?
    let look: ButtonLook
    let showsTitle: Bool
    let spoken: String?
    let native: (@MainActor @Sendable (NativeInput.Element) -> Void)?
    let action: @MainActor @Sendable () -> Void
    /// What it turns on is on: its icon takes the accent.
    let isOn: Bool
    /// A dot after its title: there is something behind it.
    let isMarked: Bool
    @Environment(\.isEnabled) private var isEnabled

    init(
      _ title: String, symbol: Symbol? = nil, look: ButtonLook = .standard,
      showsTitle: Bool = true, isOn: Bool = false, isMarked: Bool = false,
      spoken: String? = nil,
      native: (@MainActor @Sendable (NativeInput.Element) -> Void)? = nil,
      action: @escaping @MainActor @Sendable () -> Void
    ) {
      self.title = title
      self.symbol = symbol
      self.look = look
      self.showsTitle = showsTitle
      self.isOn = isOn
      self.isMarked = isMarked
      self.spoken = spoken
      self.native = native
      self.action = action
    }

    var body: some View {
      // An empty title leaves the tooltip to whoever shows the button.
      if showsTitle || title.isEmpty { button } else { button.help(title) }
    }

    private var button: some View {
      let (title, symbol, showsTitle) = (title, symbol, showsTitle)
      #if os(Windows)
        // A contrast theme has its own colours for each button: the accent is left to it.
        let isPlain = self.look == .accent && DesktopDisplay.shared.increasedContrast
        let look: ButtonLook = isPlain ? .standard : self.look
      #else
        let look = self.look
      #endif
      let (name, native) = (spoken ?? title, native)
      let isAccent = look == .accent && isEnabled
      let isMarked = isMarked
      return SwiftCrossUI.Button(action: action) {
        HStack(spacing: 8) {
          if let symbol {
            SymbolView(symbol, tone: isAccent ? .onAccent : isOn ? .accent : .primary)
          }
          if showsTitle {
            if isAccent {
              Text(title).foregroundColor(.onAccent)
            } else {
              Text(title)
            }
          }
          if isMarked { NewMark() }
        }
        .frame(minHeight: 20)
      }
      .inspect([.onCreate, .afterUpdate]) { button in
        NativeLook.apply(look, to: button)
        #if os(Windows)
          NativeLook.centerWords(of: button)
        #endif
        NativeAccessibility.setLabel(name, of: button)
        native?(button)
      }
    }
  }

  extension View {
    /// The first button in this view made bare: a menu's, which SwiftCrossUI makes itself.
    func subtleButton() -> some View {
      inspect([.onCreate, .afterUpdate]) { NativeLook.makeSubtle(firstButtonIn: $0) }
    }
  }

  extension Color {
    /// Behind the one chosen of a list, under its words.
    @MainActor static var chosenRow: Color {
      .adaptive(
        light: Color(red: 0, green: 0, blue: 0, opacity: 0.06),
        dark: Color(red: 1, green: 1, blue: 1, opacity: 0.08))
    }

    /// Behind the tab in front, alone in a bar: stronger than a row's, which has its neighbours'
    /// words around it.
    @MainActor static var chosenTab: Color {
      .adaptive(
        light: Color(red: 0, green: 0, blue: 0, opacity: 0.1),
        dark: Color(red: 1, green: 1, blue: 1, opacity: 0.13))
    }

    /// The words of an accent button: WinUI's accent is light in the dark, GNOME's is not.
    @MainActor static var onAccent: Color {
      #if os(Windows)
        .adaptive(light: .white, dark: .black)
      #else
        .white
      #endif
    }
  }

  /// A line of a window's navigation: a page, or the title of a group of them.
  struct NavigationLine: Equatable {
    var id: String
    var title: String
    /// `nil` for the title of a group.
    var symbol: Symbol?
  }

  struct NavigationContent {
    var lines: [NavigationLine]
    var selected: String?
    /// What the list is, to a screen reader.
    var name: String
    var select: @MainActor (String) -> Void
  }

  /// A window's navigation, as Windows' Settings and GNOME's have it: the system's own list, whose
  /// selection is the page shown.
  struct NavigationList: View {
    @State private var latest: Latest<NavigationContent>
    private let content: NavigationContent

    init(
      _ lines: [NavigationLine], selected: String?, name: String,
      select: @escaping @MainActor (String) -> Void
    ) {
      let content = NavigationContent(
        lines: lines, selected: selected, name: name, select: select)
      self.content = content
      _latest = State(wrappedValue: Latest(content))
    }

    var body: some View {
      let _ = latest.value = content
      NativeNavigationList(latest: latest)
    }
  }
#endif
