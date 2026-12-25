extension RemoteTaskStatus {
  /// The four columns of the Mac's sidebar, from left to right.
  public static let columns: [RemoteTaskStatus] = [.todo, .doing, .waiting, .done]

  /// What a row swiped to the right offers: the columns before its own, in their order from left
  /// to right (#729). Terminé alone for an archived session, as on the Mac.
  public var previous: [RemoteTaskStatus] {
    guard let index = Self.columns.firstIndex(of: self) else { return [.done] }
    return Array(Self.columns[..<index])
  }

  /// What a row swiped to the left offers: the columns after its own, in their order from left to
  /// right, Terminé last (#729) — then archiving, from Terminé alone, as on the Mac.
  public var next: [RemoteTaskStatus] {
    guard let index = Self.columns.firstIndex(of: self) else { return [] }
    return Array(Self.columns[(index + 1)...]) + (self == .done ? [.archived] : [])
  }
}
