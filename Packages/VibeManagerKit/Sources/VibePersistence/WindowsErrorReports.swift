import Foundation
import VibeApplication

/// What Windows wrote about the application's own crashes and hangs (#905): the events of its
/// Application log, read by `wevtutil`, reduced to what says where a crash was.
///
/// An event also carries the computer's name, the account, and paths: only the fields named here
/// are kept, a module by its file's name alone, and any value of another shape than a version, a
/// code or a file's name is left out.
public enum WindowsErrorReports {
  public static let fileName = "windows-errors.txt"

  /// What `wevtutil` is given: the events of the last `crashReportAge`, the newest first, as XML,
  /// which is the same in every language of Windows. The Application log needs no administrator.
  /// The short names: Windows 11 refuses `/reversedirection`, which its documentation gives.
  public static var arguments: [String] {
    let age = Int(DiagnosticsCollector.crashReportAge * 1000)
    let providers = ["Application Error", "Application Hang", "Windows Error Reporting"]
      .map { "@Name='\($0)'" }.joined(separator: " or ")
    return [
      "qe", "Application",
      "/q:*[System[Provider[\(providers)] and TimeCreated[timediff(@SystemTime) <= \(age)]]]",
      "/f:xml", "/rd:true", "/c:1000", "/uni:true",
    ]
  }

  /// The fields of each event, in the order Windows writes them where it does not name them.
  private static let fields: [Int: [String]] = [
    1000: [
      "AppName", "AppVersion", "AppTimeStamp", "ModuleName", "ModuleVersion", "ModuleTimeStamp",
      "ExceptionCode", "FaultingOffset",
    ],
    1001: ["Bucket", "BucketType", "EventName", "Response", "CabId"] + (1...10).map { "P\($0)" },
    1002: ["AppName", "AppVersion"],
  ]

  /// The file of the export, from what `wevtutil` printed; `nil` for output it could not give.
  public static func attachment(
    events output: Data?, processNames: [String] = ["Polyvibe.exe"]
  ) -> DiagnosticSnapshot.Attachment {
    let text: String
    if let output {
      let found = reports(in: decoded(output), processNames: processNames)
      text =
        found.isEmpty
        ? "Windows recorded no crash of Polyvibe in the last 30 days.\n"
        : found.joined(separator: "\n")
    } else {
      text = "Windows' event log could not be read.\n"
    }
    return DiagnosticSnapshot.Attachment(name: fileName, contents: Data(text.utf8))
  }

  static func reports(in xml: String, processNames: [String]) -> [String] {
    matches("<Event[ >].*?</Event>", in: xml).compactMap { match in
      let event = match[0]
      let number = matches("<EventID[^>]*>(\\d+)</EventID>", in: event).first?[1]
      guard let id = number.flatMap({ Int($0) }), let names = fields[id] else { return nil }
      var values: [String: String] = [:]
      for (index, data) in matches(
        "<Data(?: Name=['\"]([^'\"]*)['\"])?(?:/>|>(.*?)</Data>)", in: event
      ).enumerated() {
        let name = data[1].isEmpty ? (index < names.count ? names[index] : "") : data[1]
        values[name] = data[2]
      }
      let application = id == 1001 ? values["P1"] : values["AppName"]
      guard let application,
        processNames.contains(where: { $0.caseInsensitiveCompare(application) == .orderedSame })
      else { return nil }
      let date = matches("SystemTime=['\"]([0-9TZ:.+-]+)['\"]", in: event).first?[1] ?? "unknown"
      let lines = names.compactMap { name -> String? in
        guard let value = values[name], !value.isEmpty else { return nil }
        return "\(name): \(shown(value))"
      }
      return "Date: \(date)\nEvent: \(id)\n" + lines.joined(separator: "\n") + "\n"
    }
  }

  /// A version, a code, a file's name: nothing with a blank or a separator, which a path, a name
  /// or a sentence would have.
  private static func shown(_ value: String) -> String {
    let isPlain =
      value.utf8.count <= 80
      && value.unicodeScalars.allSatisfy {
        $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil)
          || "._+-".unicodeScalars.contains($0)
      }
    return isPlain ? value : "<left out>"
  }

  /// UTF-16 as `/uni:true` asks for, with or without its mark.
  private static func decoded(_ data: Data) -> String {
    let bytes = [UInt8](data)
    guard bytes.prefix(200).contains(0) || bytes.starts(with: [0xFF, 0xFE]) else {
      return String(decoding: bytes, as: UTF8.self)
    }
    let units = stride(from: 0, to: bytes.count - 1, by: 2).map {
      UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8
    }
    return String(decoding: units, as: UTF16.self)
  }

  /// Each match and its groups, an absent one empty.
  private static func matches(_ pattern: String, in text: String) -> [[String]] {
    guard
      let expression = try? NSRegularExpression(
        pattern: pattern, options: .dotMatchesLineSeparators)
    else { return [] }
    let source = text as NSString
    return expression.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
      match in
      (0..<match.numberOfRanges).map {
        let range = match.range(at: $0)
        return range.location == NSNotFound ? "" : source.substring(with: range)
      }
    }
  }
}
