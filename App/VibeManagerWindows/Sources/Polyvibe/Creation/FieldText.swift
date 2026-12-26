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
    #if os(Windows)
      private var typed = TypedText()
      private var owner: ObjectIdentifier?
      private var told: (get: @MainActor () -> String, set: @MainActor (String) -> Void)?
    #endif

    func attach(_ element: NativeInput.Element) {
      self.element = element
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
      #if os(Windows)
        let next = owner.map(ObjectIdentifier.init)
        if next != self.owner {
          hearTyped()
          if let held = element.flatMap(NativeInput.text) { _ = typed.hear(held, model: held) }
          self.owner = next
        }
        told = (get, set)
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
