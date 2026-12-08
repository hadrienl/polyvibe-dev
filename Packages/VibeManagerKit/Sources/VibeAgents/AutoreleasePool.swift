#if !canImport(ObjectiveC)
  /// Windows and Linux have no Objective-C runtime and no pool to drain (#487): the body runs as it
  /// is, so that the readers keep the Mac's `autoreleasepool` around each chunk.
  @inline(__always)
  func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result {
    try body()
  }
#endif
