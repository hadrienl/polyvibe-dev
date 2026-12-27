#if os(Linux) || os(Windows)
  import Foundation

  /// The report of a proof that writes each of its steps once, for a script that reads it all along.
  enum ProofReport {
    /// Windows refuses to replace a file while the script has it open, a few milliseconds at a time:
    /// written again until it is, since a step left out is one the script waits for in vain. In
    /// place, so that a step never lands after the next one.
    @MainActor
    static func write(_ content: [String: Any], to path: String) {
      let step = content["step"] as? String ?? ""
      guard let data = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys])
      else { return proofLog("report \(step): not JSON") }
      write(data, step: step, to: URL(fileURLWithPath: path))
    }

    /// The same for a report already encoded; `step` names it in the log.
    @MainActor
    static func write(_ data: Data, step: String, to file: URL) {
      var refusal = ""
      for attempt in 0..<50 {
        do {
          try data.write(to: file, options: .atomic)
          if attempt > 0 {
            proofLog("report \(step): written after \(attempt) refusal(s), \(refusal)")
          }
          return
        } catch {
          refusal = "\(error)"
          Thread.sleep(forTimeInterval: 0.02)
        }
      }
      proofLog("report \(step): never written, \(refusal)")
    }
  }
#endif
