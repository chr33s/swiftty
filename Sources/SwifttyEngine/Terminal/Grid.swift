import Darwin

/// Shell-integration role of a row, from OSC 133 (FinalTerm semantic
/// prompts). Only the row where each part starts is marked.
public enum RowMark: UInt8, Sendable {
  case none
  /// `OSC 133 ; A`: a prompt starts on this row.
  case prompt
  /// `OSC 133 ; A ; k=s` (or `k=c`): a continuation prompt.
  case promptContinuation
  /// `OSC 133 ; C`: command output starts on this row.
  case output
}

/// Noncopyable screen and history storage, shared only through borrowed views.
/// Scrolling rotates row ids; resize replaces the pool and copies retained
/// cells.
public struct Grid: ~Copyable {
  public private(set) var columns: Int
  public private(set) var rows: Int

  var storage: GridStorage

  /// Nonpositive dimensions become one.
  /// History cell allocation is lazy, in chunks of at most 64 usable rows;
  /// on supported platforms history uses reclaimable, compressible mappings.
  /// - Complexity: O(rows * columns + historyCapacity).
  public init(
    columns: Int,
    rows: Int,
    historyLimitBytes: Int = 0,
    maxHistoryRows: Int = 100_000
  ) {
    self.init(
      columns: columns,
      rows: rows,
      historyLimitBytes: historyLimitBytes,
      maxHistoryRows: maxHistoryRows,
      reclaimable: true
    )
  }

  /// `reclaimable: false` forces the uncompressed heap backend.
  package init(
    columns: Int,
    rows: Int,
    historyLimitBytes: Int,
    maxHistoryRows: Int,
    reclaimable: Bool
  ) {
    storage = GridStorage(
      columns: columns,
      rows: rows,
      historyLimitBytes: historyLimitBytes,
      maxHistoryRows: maxHistoryRows,
      reclaimable: reclaimable
    )
    self.columns = storage.columns
    self.rows = storage.rows
  }

  @inline(__always)
  private func physical(_ id: Int32) -> UnsafeMutablePointer<Cell> {
    storage.physical(id)
  }

  /// A retained history row, restored in place if cold. Promotion never
  /// demotes or moves another unit, so earlier borrows stay valid.
  @inline(__always)
  private func promoted(
    _ id: Int32,
    _ reason: ScrollbackRestoreReason = .read
  ) -> UnsafeMutablePointer<Cell> {
    storage.store.ensureResident(id, reason)
    storage.store.noteAccess(id)
    return storage.store.physical(id)
  }

  // MARK: Access

  /// Borrowed row cells; valid only while this grid is borrowed.
  /// - Complexity: O(1), with no allocation.
  @_lifetime(borrow self)
  public func cells(row y: Int) -> Span<Cell> {
    checkRow(y)
    let span = Span(_unsafeStart: _unsafeRow(y), count: columns)
    return _overrideLifetime(span, borrowing: self)
  }

  /// Borrowed history cells, oldest first; valid only while this grid is
  /// borrowed. A cold row is restored in place without invalidating other
  /// borrowed rows.
  /// - Complexity: O(1) when warm, with no allocation; when cold,
  ///   O(bytes of the intersecting compression units) plus page commitment.
  @_lifetime(borrow self)
  public func historyCells(at index: Int) -> Span<Cell> {
    let span = Span(
      _unsafeStart: promoted(storage.history.id(index)),
      count: columns
    )
    return _overrideLifetime(span, borrowing: self)
  }

  public func isHistoryWrapped(_ index: Int) -> Bool {
    storage.wrapped[Int(storage.history.id(index))]
  }

  /// Mutates a row exclusively and updates its extent, including on throws.
  /// The buffer must not escape the closure. O(columns), with no allocation.
  public mutating func withMutableCells<R>(
    row y: Int,
    _ body: (inout MutableSpan<Cell>) throws -> R
  ) rethrows -> R {
    defer { _checkInvariants() }
    checkRow(y)
    let base = _unsafeRow(y)
    defer {
      var end = columns
      while end > 0 && base[end - 1].isBlank { end -= 1 }
      storage.extents[Int(storage.rowMap[y])] = Int32(end)
    }
    var span = MutableSpan(_unsafeStart: base, count: columns)
    return try body(&span)
  }

  @inline(__always)
  private func checkRow(_ y: Int) {
    precondition(y >= 0 && y < rows, "row out of bounds")
  }

  @inline(__always)
  private func checkColumn(_ x: Int) {
    precondition(x >= 0 && x < columns, "column out of bounds")
  }

  private func checkRegion(top: Int, bottom: Int, count: Int) {
    precondition(top >= 0 && top <= bottom && bottom < rows && count >= 0)
  }

  /// Internal writes must extend the row; pointers must not survive pool
  /// mutation.
  @inline(__always)
  func _unsafeRow(_ y: Int) -> UnsafeMutablePointer<Cell> {
    return physical(storage.rowMap[y])
  }

  func _unsafeCells(row y: Int) -> UnsafeBufferPointer<Cell> {
    UnsafeBufferPointer(start: _unsafeRow(y), count: columns)
  }

  /// Checked cell access. O(1), with no allocation; writes extend the row.
  @inline(__always)
  public subscript(x: Int, y: Int) -> Cell {
    get {
      checkRow(y)
      checkColumn(x)
      return _unsafeRow(y)[x]
    }
    set {
      checkRow(y)
      checkColumn(x)
      _unsafeRow(y)[x] = newValue
      extend(y, to: x + 1)
      _checkInvariants()
    }
  }

  @inline(__always)
  public func isWrapped(_ y: Int) -> Bool {
    checkRow(y)
    return storage.wrapped[Int(storage.rowMap[y])]
  }

  @inline(__always)
  public mutating func setWrapped(_ y: Int, _ value: Bool) {
    checkRow(y)
    storage.wrapped[Int(storage.rowMap[y])] = value
  }

  @inline(__always)
  public func mark(_ y: Int) -> RowMark {
    checkRow(y)
    return RowMark(
      rawValue: storage.marks[Int(storage.rowMap[y])] & ~GridStorage
        .inputLineBit
    ) ?? .none
  }

  @inline(__always)
  public mutating func setMark(_ y: Int, _ value: RowMark) {
    checkRow(y)
    let p = Int(storage.rowMap[y])
    storage.marks[p] =
      storage.marks[p] & GridStorage.inputLineBit | value.rawValue
  }

  /// Whether row `y` starts the command line being edited (OSC 133 ; B).
  public func isInputLine(_ y: Int) -> Bool {
    checkRow(y)
    return storage.marks[Int(storage.rowMap[y])] & GridStorage.inputLineBit != 0
  }

  public mutating func setInputLine(_ y: Int, _ value: Bool) {
    checkRow(y)
    let p = Int(storage.rowMap[y])
    storage.marks[p] =
      value
      ? storage.marks[p] | GridStorage.inputLineBit
      : storage.marks[p] & ~GridStorage.inputLineBit
  }

  public mutating func clearMarks(_ y: Int) {
    defer { _checkInvariants() }
    checkRow(y)
    storage.marks[Int(storage.rowMap[y])] = 0
  }

  /// Both per-row flags as one byte, for copying rows (reflow).
  func markBits(_ y: Int) -> UInt8 {
    checkRow(y)
    return storage.marks[Int(storage.rowMap[y])]
  }

  /// Merging rows keeps the first semantic role and any input-line flag.
  static func mergingMarkBits(_ first: UInt8, _ second: UInt8) -> UInt8 {
    let role = first & ~GridStorage.inputLineBit
    return (role == 0 ? second & ~GridStorage.inputLineBit : role)
      | ((first | second) & GridStorage.inputLineBit)
  }

  func historyMarkBits(_ index: Int) -> UInt8 {
    storage.marks[Int(storage.history.id(index))]
  }

  @inline(__always)
  public func extent(_ y: Int) -> Int {
    checkRow(y)
    return Int(storage.extents[Int(storage.rowMap[y])])
  }

  /// Records that cells before `x` on row `y` may be non-blank.
  @inline(__always)
  func extend(_ y: Int, to x: Int) {
    checkRow(y)
    let p = Int(storage.rowMap[y])
    precondition(x >= 0 && x <= columns)
    if storage.extents[p] < Int32(x) { storage.extents[p] = Int32(x) }
  }

  // MARK: History

  public var historyCount: Int { storage.history.count }

  /// History lines dropped off the top since the last clear.
  public var historyEvicted: Int { storage.history.evicted + storage.dropped }

  public var historyCapacity: Int { storage.history.capacity }

  /// History line `index` (0 = oldest): full-width cells and wrap flag.
  /// Promotes a cold row; read-only scans use `withHistoryLine`.
  func historyLine(
    _ index: Int
  ) -> (cells: UnsafeBufferPointer<Cell>, wrapped: Bool) {
    let id = storage.history.id(index)
    return (
      UnsafeBufferPointer(start: promoted(id), count: columns),
      storage.wrapped[Int(id)]
    )
  }

  /// Reads history line `index` without changing residency. The buffer
  /// may be scan scratch: it is valid only inside `body`, which must not
  /// start another history scan.
  func withHistoryLine<R, E: Error>(
    _ index: Int,
    _ body: (UnsafeBufferPointer<Cell>, Bool) throws(E) -> R
  ) throws(E) -> R {
    let id = storage.history.id(index)
    let wrapped = storage.wrapped[Int(id)]
    return try storage.store.withRow(id) { cells throws(E) in
      try body(cells, wrapped)
    }
  }

  public func historyMark(_ index: Int) -> RowMark {
    RowMark(
      rawValue: storage.marks[Int(storage.history.id(index))] & ~GridStorage
        .inputLineBit
    ) ?? .none
  }

  func isHistoryInputLine(_ index: Int) -> Bool {
    storage.marks[Int(storage.history.id(index))] & GridStorage.inputLineBit
      != 0
  }

  func setHistoryInputLine(_ index: Int, _ value: Bool) {
    let p = Int(storage.history.id(index))
    storage.marks[p] =
      value
      ? storage.marks[p] | GridStorage.inputLineBit
      : storage.marks[p] & ~GridStorage.inputLineBit
  }

  /// Rewrites every history row in place, oldest first (grapheme
  /// compaction): cold units are restored once up front, then each row's
  /// cells up to its extent are passed to `body`.
  func rewriteHistory(_ body: (UnsafeMutableBufferPointer<Cell>) -> Void) {
    let store = storage.store.shared
    if store.pointee.compressedUnits > 0 {
      storage.store.restoreAll(.compaction)
    }
    for i in 0 ..< storage.history.count {
      let id = storage.history.id(i)
      body(
        UnsafeMutableBufferPointer(
          start: storage.store.physical(id),
          count: Int(storage.extents[Int(id)])
        )
      )
    }
    storage.store.invalidateVerdicts()
  }

  /// Moves top rows into history, recycling evicted rows.
  /// O(min(count, height) * (rows + columns)); chunk allocation is lazy.
  public mutating func scrollUpIntoHistory(
    count: Int,
    bottom: Int? = nil,
    fill cell: Cell
  ) {
    defer { _checkInvariants() }
    let bottom = bottom ?? rows - 1
    checkRegion(top: 0, bottom: bottom, count: count)
    guard storage.history.capacity > 0 else {
      scrollUp(top: 0, bottom: bottom, count: count, fill: cell)
      storage.dropped += min(count, bottom + 1)
      return
    }
    let deferring = storage.deferClears && cell.isBlank
    for _ in 0 ..< min(count, bottom + 1) {
      let top = storage.rowMap[0]
      // History never holds stale cells.
      if storage.hasStaleRows { resolveStale(Int(top)) }
      let fresh = storage.pushHistory(top)
      if bottom == rows - 1 {
        storage.shiftRowMap()
      } else if bottom > 0 {
        storage.rowMap.update(from: storage.rowMap + 1, count: bottom)
      }
      storage.rowMap[bottom] = fresh
      if deferring {
        // The next line overwrites most old cells; the rest blank later.
        let p = Int(fresh)
        storage.stale[p] = max(storage.stale[p], storage.extents[p])
        storage.extents[p] = 0
        storage.hasStaleRows = true
        if storage.staleCount < GridStorage.staleListCapacity {
          storage.staleList[storage.staleCount] = fresh
        }
        storage.staleCount += 1
        setWrapped(bottom, false)
        clearMarks(bottom)
      } else {
        clear(rows: bottom ..< bottom + 1, with: cell)
      }
    }
  }

  /// Clears a recycled row for the next line, which overwrites most old
  /// cells; the rest blank later (`resolveStaleRows`, `prepareWrite`), as
  /// `scrollUpIntoHistory` does inline.
  @inline(__always)
  private mutating func clearLazily(row y: Int) {
    let fresh = storage.rowMap[y]
    let p = Int(fresh)
    storage.stale[p] = max(storage.stale[p], storage.extents[p])
    storage.extents[p] = 0
    storage.hasStaleRows = true
    if storage.staleCount < GridStorage.staleListCapacity {
      storage.staleList[storage.staleCount] = fresh
    }
    storage.staleCount += 1
    setWrapped(y, false)
    clearMarks(y)
  }

  @inline(__always)
  mutating func resolveStaleRows() {
    guard storage.hasStaleRows else { return }
    resolveAllStale()
  }

  @inline(never)
  private mutating func resolveAllStale() {
    storage.hasStaleRows = false
    let count = storage.staleCount
    storage.staleCount = 0
    if count <= GridStorage.staleListCapacity {
      for i in 0 ..< count { resolveStale(Int(storage.staleList[i])) }
    } else {
      for y in 0 ..< rows { resolveStale(Int(storage.rowMap[y])) }
    }
  }

  @inline(__always)
  private func resolveStale(_ p: Int) {
    let end = Int(storage.stale[p])
    guard end != 0 else { return }
    let extent = Int(storage.extents[p])
    if end > extent {
      Self.fill(physical(Int32(p)) + extent, end - extent, .blank)
    }
    storage.stale[p] = 0
  }

  /// Blanks stale cells a write from `x` would bring under the extent.
  @inline(__always)
  func prepareWrite(_ y: Int, from x: Int) {
    guard storage.hasStaleRows else { return }
    let p = Int(storage.rowMap[y])
    let extent = Int(storage.extents[p])
    let end = min(x, Int(storage.stale[p]))
    if end > extent {
      Self.fill(physical(Int32(p)) + extent, end - extent, .blank)
    }
  }

  /// Appends a copy of `source` as the newest history line (reflow).
  mutating func appendHistory(
    _ source: UnsafeBufferPointer<Cell>,
    wrapped isWrapped: Bool,
    marks markBits: UInt8 = 0
  ) {
    guard storage.history.capacity > 0 else { return }
    let id: Int32
    if storage.history.isFull {
      id = storage.history.id(0)
      _ = storage.history.push(id)
    } else {
      id = storage.takeRow()
      _ = storage.history.push(id)
    }
    write(id, source, wrapped: isWrapped, marks: markBits)
  }

  /// Recycles history rows and resets eviction counts without allocating.
  /// Compressed units are discarded without decoding and fully free units
  /// release their physical backing. O(historyCount + resident history cells).
  public mutating func clearHistory() {
    storage.clearHistory()
    _checkInvariants()
  }

  // MARK: Mutation

  /// Fills a checked row range. O(to - from), with no allocation.
  public mutating func fill(
    row y: Int,
    from x0: Int,
    to x1: Int,
    with cell: Cell
  ) {
    defer { _checkInvariants() }
    checkRow(y)
    precondition(x0 >= 0 && x0 <= x1 && x1 <= columns)
    guard x0 < x1 else { return }
    if cell.isBlank {
      // Cells past the extent are already blank.
      let p = Int(storage.rowMap[y])
      let e = Int(storage.extents[p])
      let end = min(x1, e)
      if x0 < end { Self.fill(_unsafeRow(y) + x0, end - x0, cell) }
      if x1 >= e, x0 < e { storage.extents[p] = Int32(x0) }
    } else {
      Self.fill(_unsafeRow(y) + x0, x1 - x0, cell)
      extend(y, to: x1)
    }
  }

  /// Clears rows and their metadata. O(range.count * columns), no allocation.
  public mutating func clear(rows range: Range<Int>, with cell: Cell) {
    defer { _checkInvariants() }
    precondition(range.lowerBound >= 0 && range.upperBound <= rows)
    for y in range {
      fill(row: y, from: 0, to: columns, with: cell)
      setWrapped(y, false)
      clearMarks(y)
    }
  }

  /// Scrolls logical rows `top...bottom` up by `count`; vacated rows at the
  /// bottom are filled. O(height + count * columns), with no allocation.
  public mutating func scrollUp(
    top: Int,
    bottom: Int,
    count: Int,
    fill cell: Cell
  ) {
    defer { _checkInvariants() }
    checkRegion(top: top, bottom: bottom, count: count)
    let height = bottom - top + 1
    let n = min(count, height)
    guard n > 0 else { return }
    if n == 1, height == rows, height > 1 {
      // The whole screen by a line: slide the window, as a line feed does.
      let first = storage.rowMap[0]
      storage.shiftRowMap()
      storage.rowMap[rows - 1] = first
    } else if n < height {
      rotate(top, bottom + 1, by: n)
    }
    // An in-place scroll (alternate screen) defers like scrollUpIntoHistory.
    if storage.deferClears, cell.isBlank {
      clearLazily(rows: bottom + 1 - n ..< bottom + 1)
    } else {
      clear(rows: bottom + 1 - n ..< bottom + 1, with: cell)
    }
  }

  /// Out of line, so `scrollUp` stays small enough to inline.
  @inline(never)
  private mutating func clearLazily(rows range: Range<Int>) {
    for y in range { clearLazily(row: y) }
  }

  /// Scrolls logical rows `top...bottom` down by `count`; vacated rows at
  /// the top are filled. O(height + count * columns), with no allocation.
  public mutating func scrollDown(
    top: Int,
    bottom: Int,
    count: Int,
    fill cell: Cell
  ) {
    defer { _checkInvariants() }
    checkRegion(top: top, bottom: bottom, count: count)
    let height = bottom - top + 1
    let n = min(count, height)
    guard n > 0 else { return }
    if n < height { rotate(top, bottom + 1, by: height - n) }
    clear(rows: top ..< top + n, with: cell)
  }

  /// Shifts cells at `x` right, dropping overflow. O(columns), no allocation.
  public mutating func insertCells(
    row y: Int,
    at x: Int,
    count: Int,
    fill cell: Cell
  ) {
    defer { _checkInvariants() }
    checkRow(y)
    precondition(x >= 0 && x <= columns && count >= 0)
    let base = _unsafeRow(y)
    let n = min(count, columns - x)
    guard n > 0 else { return }
    if columns - x - n > 0 {
      (base + x + n).update(from: base + x, count: columns - x - n)
    }
    Self.fill(base + x, n, cell)
    extend(y, to: min(columns, max(extent(y) + n, cell.isBlank ? 0 : x + n)))
  }

  /// Removes cells at `x`, shifting left and filling the end.
  /// O(columns), with no allocation.
  public mutating func deleteCells(
    row y: Int,
    at x: Int,
    count: Int,
    fill cell: Cell
  ) {
    defer { _checkInvariants() }
    checkRow(y)
    precondition(x >= 0 && x <= columns && count >= 0)
    let base = _unsafeRow(y)
    let n = min(count, columns - x)
    guard n > 0 else { return }
    if columns - x - n > 0 {
      (base + x).update(from: base + x + n, count: columns - x - n)
    }
    Self.fill(base + columns - n, n, cell)
    if !cell.isBlank { extend(y, to: columns) }
  }

  /// Replaces row `y` with `source` (padded with blanks).
  func setRow(
    _ y: Int,
    _ source: UnsafeBufferPointer<Cell>,
    wrapped isWrapped: Bool,
    marks markBits: UInt8 = 0
  ) {
    checkRow(y)
    write(storage.rowMap[y], source, wrapped: isWrapped, marks: markBits)
  }

  private func write(
    _ id: Int32,
    _ source: UnsafeBufferPointer<Cell>,
    wrapped isWrapped: Bool,
    marks markBits: UInt8 = 0
  ) {
    var n = min(source.count, columns)
    while n > 0, source[n - 1].isBlank { n -= 1 }
    storage.store.ensureResident(id, .recycle)
    storage.store.noteWrite(id)
    let base = physical(id)
    if n > 0 { base.update(from: source.baseAddress!, count: n) }
    // Blank the remainder only up to the previous extent.
    let old = Int(storage.extents[Int(id)])
    if n < old { Self.fill(base + n, old - n, .blank) }
    storage.extents[Int(id)] = Int32(n)
    storage.wrapped[Int(id)] = isWrapped
    storage.marks[Int(id)] = markBits
  }

  private func clearWrapPadding(_ id: Int32) {
    let row = physical(id)
    for x in 0 ..< Int(storage.extents[Int(id)])
    where row[x].flags.contains(.spacerHead) {
      row[x].attributes.flags.remove(.spacerHead)
    }
  }

  /// Keeps top-left content and history without reflow. Replaces the pool.
  /// O(new screen cells + retained cells + row capacity), allocating storage.
  public mutating func resize(columns newColumns: Int, rows newRows: Int) {
    defer { _checkInvariants() }
    let newColumns = max(1, newColumns)
    let newRows = max(1, newRows)
    guard newColumns != columns || newRows != rows else { return }
    var fresh = Grid(
      columns: newColumns,
      rows: newRows,
      historyLimitBytes: storage.historyLimitBytes,
      maxHistoryRows: storage.maxHistoryRows,
      reclaimable: storage.reclaimable
    )
    // A wide character whose tail is cut off becomes blank on both
    // screen and history rows. Omit its lead before copying the row.
    func retainedCount(_ row: UnsafePointer<Cell>, extent: Int) -> Int {
      let count = min(extent, newColumns)
      return count > 0 && row[count - 1].width == 2 ? count - 1 : count
    }
    // Cold source rows are read through scan scratch, not restored.
    for i in 0 ..< storage.history.count {
      let id = storage.history.id(i)
      storage.store.withRow(id) { source in
        fresh.appendHistory(
          UnsafeBufferPointer(
            start: source.baseAddress!,
            count: retainedCount(
              source.baseAddress!,
              extent: Int(storage.extents[Int(id)])
            )
          ),
          wrapped: newColumns == columns && storage.wrapped[Int(id)],
          marks: storage.marks[Int(id)],
        )
      }
      if newColumns != columns {
        fresh.clearWrapPadding(fresh.storage.history.id(fresh.historyCount - 1))
      }
    }
    for y in 0 ..< min(rows, newRows) {
      let source = UnsafePointer(_unsafeRow(y))
      fresh.setRow(
        y,
        UnsafeBufferPointer(
          start: source,
          count: retainedCount(source, extent: extent(y))
        ),
        wrapped: newColumns == columns && isWrapped(y),
        marks: markBits(y),
      )
      if newColumns != columns {
        fresh.clearWrapPadding(fresh.storage.rowMap[y])
      }
    }
    self = fresh
  }

  /// Replaces the pool with a blank grid using the same history limits.
  /// O(rows * columns + row capacity), allocating new storage.
  public mutating func reset(columns newColumns: Int, rows newRows: Int) {
    defer { _checkInvariants() }
    self = Grid(
      columns: newColumns,
      rows: newRows,
      historyLimitBytes: storage.historyLimitBytes,
      maxHistoryRows: storage.maxHistoryRows,
      reclaimable: storage.reclaimable
    )
  }

  func checkInvariants(screenOnly: Bool = false) -> Bool {
    storage.checkInvariants(screenOnly: screenOnly)
  }

  @inline(__always)
  func _checkInvariants() {
    #if SWIFTTY_INTERNAL_CHECKS
    precondition(storage.checkBounds(), "invalid grid storage bounds")
    #endif
  }

  // MARK: Helpers

  @inline(__always)
  static func fill(_ p: UnsafeMutablePointer<Cell>, _ count: Int, _ cell: Cell)
  {
    guard count > 0 else { return }
    if MemoryLayout<Cell>.stride == 16 {
      // Cell's size is 15 bytes; widen to a full 16-byte pattern.
      var pattern = SIMD4<UInt32>()
      withUnsafeMutableBytes(of: &pattern) {
        $0.storeBytes(of: cell, as: Cell.self)
      }
      // Direct stores avoid the pattern-fill call for short rows.
      // Larger clears retain the library's bulk implementation.
      if count <= 128 {
        let raw = UnsafeMutableRawPointer(p)
        let grouped = count & ~3
        var i = 0
        while i < grouped {
          raw.storeBytes(
            of: pattern,
            toByteOffset: i &* 16,
            as: SIMD4<UInt32>.self
          )
          raw.storeBytes(
            of: pattern,
            toByteOffset: (i &+ 1) &* 16,
            as: SIMD4<UInt32>.self
          )
          raw.storeBytes(
            of: pattern,
            toByteOffset: (i &+ 2) &* 16,
            as: SIMD4<UInt32>.self
          )
          raw.storeBytes(
            of: pattern,
            toByteOffset: (i &+ 3) &* 16,
            as: SIMD4<UInt32>.self
          )
          i &+= 4
        }
        while i < count {
          raw.storeBytes(
            of: pattern,
            toByteOffset: i &* 16,
            as: SIMD4<UInt32>.self
          )
          i &+= 1
        }
      } else {
        withUnsafeBytes(of: &pattern) {
          memset_pattern16(p, $0.baseAddress!, count * 16)
        }
      }
    } else {
      p.update(repeating: cell, count: count)
    }
  }

  private func rotate(_ lo: Int, _ hi: Int, by k: Int) {
    let n = hi - lo
    if k == 1 {  // the common line-feed case
      let first = storage.rowMap[lo]
      (storage.rowMap + lo).update(from: storage.rowMap + lo + 1, count: n - 1)
      storage.rowMap[hi - 1] = first
    } else if k == n - 1 {
      let last = storage.rowMap[hi - 1]
      (storage.rowMap + lo + 1).update(from: storage.rowMap + lo, count: n - 1)
      storage.rowMap[lo] = last
    } else {
      reverse(lo, lo + k)
      reverse(lo + k, hi)
      reverse(lo, hi)
    }
  }

  private func reverse(_ lo: Int, _ hi: Int) {
    var i = lo
    var j = hi - 1
    while i < j {
      let t = storage.rowMap[i]
      storage.rowMap[i] = storage.rowMap[j]
      storage.rowMap[j] = t
      i += 1
      j -= 1
    }
  }
}

// MARK: Checkpoint (docs/specs/durability.md §6)

extension Grid {
  /// Logical rows only: history oldest first, then the screen, each with
  /// wrap, mark and extent. Stale cells are resolved first; storage
  /// pools, chunk residency and compression are not state.
  package mutating func checkpoint(into w: inout CheckpointWriter) {
    resolveStaleRows()
    w.int(columns)
    w.int(rows)
    w.int(storage.historyLimitBytes)
    w.int(storage.maxHistoryRows)
    w.int(storage.history.evicted)
    w.int(storage.dropped)
    w.int(storage.history.count)
    for i in 0 ..< storage.history.count {
      let id = storage.history.id(i)
      storage.store.withRow(id) { cells in w.cells(cells) }
      w.bool(storage.wrapped[Int(id)])
      w.u8(storage.marks[Int(id)])
      w.int(Int(storage.extents[Int(id)]))
    }
    for y in 0 ..< rows {
      let p = Int(storage.rowMap[y])
      w.cells(_unsafeCells(row: y))
      w.bool(storage.wrapped[p])
      w.u8(storage.marks[p])
      w.int(Int(storage.extents[p]))
    }
  }

  package static func restored(
    from r: inout CheckpointReader,
    maxColumns: Int = 4096,
    maxRows: Int = 4096
  ) throws(CheckpointError) -> Grid {
    let columns = try r.bounded(1 ... maxColumns)
    let rows = try r.bounded(1 ... maxRows)
    let limitBytes = try r.bounded(0 ... Int(Int32.max))
    let maxHistory = try r.bounded(0 ... 10_000_000)
    let evicted = try r.bounded(0 ... Int.max / 2)
    let dropped = try r.bounded(0 ... Int.max / 2)
    var grid = Grid(
      columns: columns,
      rows: rows,
      historyLimitBytes: limitBytes,
      maxHistoryRows: maxHistory
    )
    let count = try r.count(max: grid.storage.history.capacity, minimumSize: 16)
    for _ in 0 ..< count {
      let cells = try r.cells(columns: columns)
      let wrapped = try r.bool()
      let marks = try r.u8()
      let extent = try r.bounded(0 ... columns)
      cells.withUnsafeBufferPointer {
        grid.appendHistory($0, wrapped: wrapped, marks: marks)
      }
      let id = Int(grid.storage.history.id(grid.storage.history.count - 1))
      grid.storage.extents[id] = Int32(extent)
    }
    grid.storage.history.restoreEvicted(evicted)
    grid.storage.dropped = dropped
    for y in 0 ..< rows {
      let cells = try r.cells(columns: columns)
      let wrapped = try r.bool()
      let marks = try r.u8()
      let extent = try r.bounded(0 ... columns)
      let p = Int(grid.storage.rowMap[y])
      let row = grid._unsafeRow(y)
      for x in 0 ..< columns { row[x] = cells[x] }
      grid.storage.wrapped[p] = wrapped
      grid.storage.marks[p] = marks
      grid.storage.extents[p] = Int32(extent)
    }
    grid._checkInvariants()
    return grid
  }
}
