#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibePresentation

  /// The text of a field, bound to a model whose text never takes the place of what is being typed
  /// (#497). GTK tells each change as it is made: only WinUI needs `TypedText`'s rule.
  ///
  /// `get` reads the model itself, on both systems: a copy taken for a layout is late by the letters
  /// typed since, and would be written over them (#887).
  @MainActor
  final class FieldText {
    private(set) weak var element: NativeInput.Element?
    private var told: (get: @MainActor () -> String, set: @MainActor (String) -> Void)?
    /// What `showModel` last wrote, and what the field held of it.
    private var written: (text: String, held: String)?
    #if os(Windows)
      private var typed = TypedText()
      private var owner: ObjectIdentifier?
    #endif

    func attach(_ element: NativeInput.Element) {
      self.element = element
      written = nil
      #if os(Windows)
        typed = TypedText()
      #endif
    }

    /// As `attach`, for a field whose keys nobody else listens to first: what is typed is told before
    /// Enter does anything with it.
    func follow(_ element: NativeInput.Element) {
      attach(element)
      #if os(Windows)
        NativeInput.observeKeys(of: element) { [weak self] key in
          if key.name == .enter { self?.hearTyped() }
          return false
        }
      #endif
    }

    /// `owner`: whose text it is, for a field that stays when the session shown changes. What was
    /// typed for the one before is told to it, never to the next.
    func binding(
      of owner: AnyObject? = nil, get: @escaping @MainActor () -> String,
      set: @escaping @MainActor (String) -> Void
    ) -> SwiftCrossUI.Binding<String> {
      defer { told = (get, set) }
      #if os(Windows)
        let next = owner.map(ObjectIdentifier.init)
        if next != self.owner {
          hearTyped()
          if let held = element.flatMap(NativeInput.text) { _ = typed.hear(held, model: held) }
          self.owner = next
        }
        return SwiftCrossUI.Binding(
          get: { [weak self] in
            let model = get()
            guard let self, let held = self.element.flatMap(NativeInput.text) else { return model }
            return self.typed.shown(field: held, model: model)
          },
          set: { [weak self] text in
            guard let self else { return set(text) }
            if let told = self.typed.hear(text, model: get()) { set(told) }
          })
      #else
        return SwiftCrossUI.Binding(get: { get() }, set: { set($0) })
      #endif
    }

    /// As `binding`, for a field of several lines, whose text SwiftCrossUI reads while it lays out.
    /// The model read there would be observed by the field and by each view around it, all laid out
    /// again at each key. The field's own text is read instead, and `showModel` writes the model's.
    func ownBinding(
      of owner: AnyObject? = nil, get: @escaping @MainActor () -> String,
      set: @escaping @MainActor (String) -> Void
    ) -> SwiftCrossUI.Binding<String> {
      let model = binding(of: owner, get: get, set: set)
      return SwiftCrossUI.Binding(
        get: { [weak self] in self?.element.flatMap(NativeInput.editorText) ?? "" },
        set: { model.wrappedValue = $0 })
    }

    /// Puts the model's text in a field of several lines when it is another. To be called once the
    /// layout is made, where nothing is observed. Whether it wrote: the field may need another size.
    func showModel() -> Bool {
      guard let element, let told, let held = NativeInput.editorText(of: element) else {
        return false
      }
      #if os(Windows)
        let text = typed.shown(field: held, model: told.get())
      #else
        let text = told.get()
      #endif
      // A text the field does not hold as it is given is not written for ever.
      guard text != held, text != written?.text || held != written?.held else { return false }
      NativeInput.setEditorText(text, of: element)
      written = (text, NativeInput.editorText(of: element) ?? "")
      return true
    }

    /// Before a key that sends what is typed: WinUI may not have told the last letters yet.
    func hearTyped() {
      #if os(Windows)
        guard let told, let held = element.flatMap(NativeInput.text),
          typed.isAhead(field: held, model: told.get()),
          let text = typed.hear(held, model: told.get())
        else { return }
        told.set(text)
      #endif
    }
  }
#endif
