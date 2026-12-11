#if os(Windows)
  import CWinUIApartment
  import Foundation

  /// The COM apartment WinUI runs in (#756): swift-winui 0.2.2 starts it in the multi-threaded one,
  /// where a UI Automation client walking the window kills it (moreSwift/swift-cross-ui#787), so
  /// swift-winui's `RoInitialize` is made to ask for the single-threaded apartment XAML expects
  /// (see CWinUIApartment.h). A second instance, which only hands its activation to the first and
  /// quits, keeps the multi-threaded one. `POLYVIBE_APARTMENT=mta` leaves every launch as
  /// swift-winui starts it, for the CI's comparison.
  enum WinUIApartment {
    /// What `choose()` found and did, then what `started()` saw: for the measures.
    nonisolated(unsafe) private(set) static var report: [String: Any] = [:]

    static var requested: String {
      let asked = ProcessInfo.processInfo.environment["POLYVIBE_APARTMENT"]?.lowercased()
      return asked == "mta" ? "mta" : "sta"
    }

    /// Before WinUI starts, on the main thread, once: the main thread's apartment then, and the
    /// redirection unless the multi-threaded apartment is asked for or another instance runs.
    ///
    /// The mutex follows the key WinUIBackend hands activations by (`AppInstance`, the process's
    /// name), not the data folder: it tells whether WinUIBackend will redirect this launch to
    /// another one and wait for it, whatever else decides that the application may run.
    static func choose() {
      // Taken in either apartment, so that the first launch is seen whatever it asked for.
      let name = "Local\\Polyvibe-first-instance-\(ProcessInfo.processInfo.processName)"
      let first = name.withCString(encodedAs: UTF16.self) {
        polyvibe_apartment_first_instance($0) != 0
      }
      var report: [String: Any] = [
        "requested": requested, "atEntry": current(), "firstInstance": first,
      ]
      if requested == "sta", first {
        report["patchedSlots"] = Int(polyvibe_apartment_redirect_ro_initialize())
      }
      self.report = report
      proofLog("apartment: \(describe(report))")
    }

    /// Once WinUI runs, on its thread: the main thread's apartment, and what the redirection did.
    static func started() {
      report["atWindow"] = current()
      let hook = polyvibe_apartment_hook_report()
      if hook.requested != 0 {
        report["redirection"] = [
          "patchedSlots": Int(hook.patchedSlots),
          "mainThreadCalls": Int(hook.mainThreadCalls),
          "firstRequest": Int(hook.firstRequest),
          "singleThreadedResult": hex(hook.singleThreadedResult),
          "fellBack": hook.fellBack != 0,
          "returnedResult": hex(hook.returnedResult),
        ]
      }
      proofLog("apartment: \(describe(report))")
    }

    /// The calling thread's apartment, as `CoGetApartmentType` names it.
    static func current() -> String {
      var type: Int32 = 0
      var qualifier: Int32 = 0
      let result = polyvibe_apartment_current(&type, &qualifier)
      guard result == 0 else { return "none (\(hex(result)))" }
      let types = [-1: "current", 0: "STA", 1: "MTA", 2: "NA", 3: "MainSTA"]
      let qualifiers = [
        0: "", 1: " implicit MTA", 2: " NA on MTA", 3: " NA on STA", 4: " NA on implicit MTA",
        5: " NA on MainSTA", 6: " application STA", 7: " reserved",
      ]
      return (types[Int(type)] ?? "\(type)") + (qualifiers[Int(qualifier)] ?? " \(qualifier)")
    }

    private static func hex(_ value: Int32) -> String {
      String(format: "0x%08X", UInt32(bitPattern: value))
    }

    private static func describe(_ report: [String: Any]) -> String {
      let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
      return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\(report)"
    }
  }
#endif
