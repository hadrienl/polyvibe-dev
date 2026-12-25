import Foundation

/// Which Mac the phone's list of sessions is the whole list of (#709), for what is folded on that
/// Mac to be pruned against it alone. The channel keeps the last list across a reconnection, for
/// the screen to stay as it was: until the Mac opened to sends its own, that list may be another
/// Mac's.
public struct RemoteListOwner: Equatable, Sendable {
  /// The Mac the channel was last opened to.
  public private(set) var openedMacID: String?
  /// The Mac the list is of, once it sent one since the channel was opened to it.
  public private(set) var listedMacID: String?

  public init() {}

  /// The channel opens to `macID`: a list of another Mac is no longer this one's. One of the same
  /// Mac, kept across a reconnection, still is.
  public mutating func opened(_ macID: String?) {
    openedMacID = macID
    if listedMacID != macID { listedMacID = nil }
  }

  /// The Mac opened to sent its whole list.
  public mutating func listed() {
    listedMacID = openedMacID
  }

  /// The Mac left the phone's list (#521): its list is gone with it.
  public mutating func forgotten() {
    listedMacID = nil
  }

  /// Whether the list is the whole list of `macID`, which its folds may be pruned against.
  public func canPrune(for macID: String?) -> Bool {
    guard let macID else { return false }
    return listedMacID == macID
  }
}
