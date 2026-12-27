#if os(Windows)
  import SwiftCrossUI
  import UWP
  import WinAppSDK
  import WinUI
  import WinUIBackend

  /// The sidebar's edge, dragged to resize it (#881).
  struct SidebarGrip: WinUIElementRepresentable {
    static let width = 6.0

    @MainActor
    final class Coordinator {
      var began: (width: Double, x: Double)?
    }

    let column: SidebarColumn

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeWinUIElement(context: Context) -> WinUI.Grid {
      let grip = WinUI.Grid()
      // Seen by the pointer, and by nobody else.
      grip.background = WinUI.SolidColorBrush(UWP.Color(a: 1, r: 128, g: 128, b: 128))
      grip.protectedCursor = WinAppSDK.InputSystemCursor.create(.sizeWestEast)
      WinUI.AutomationProperties.setAccessibilityView(grip, .raw)
      let coordinator = context.coordinator
      let column = column
      grip.pointerPressed.addHandler { [coordinator, weak grip] _, args in
        MainActor.assumeIsolated {
          // In the window's coordinates: the grip itself moves with the pointer.
          guard let args, let point = try? args.getCurrentPoint(nil) else { return }
          coordinator.began = (column.width, Double(point.position.x))
          _ = try? grip?.capturePointer(args.pointer)
          args.handled = true
        }
      }
      grip.pointerMoved.addHandler { [coordinator] _, args in
        MainActor.assumeIsolated {
          guard let began = coordinator.began, let args,
            let point = try? args.getCurrentPoint(nil)
          else { return }
          column.resize(to: began.width + Double(point.position.x) - began.x)
          args.handled = true
        }
      }
      grip.pointerReleased.addHandler { [weak grip] _, args in
        MainActor.assumeIsolated {
          guard let args else { return }
          try? grip?.releasePointerCapture(args.pointer)
        }
      }
      grip.pointerCaptureLost.addHandler { [coordinator] _, _ in
        MainActor.assumeIsolated {
          guard coordinator.began != nil else { return }
          coordinator.began = nil
          column.resized()
        }
      }
      return grip
    }

    func updateWinUIElement(_: WinUI.Grid, context _: Context) {}

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
    ) -> ViewSize {
      ViewSize(Self.width, proposal.height ?? 400)
    }
  }
#endif
