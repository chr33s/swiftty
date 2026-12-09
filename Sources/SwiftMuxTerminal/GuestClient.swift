import Darwin
import Dispatch
import Foundation
import SwiftMuxClient
import SwiftMuxProtocol
import TTYKit

/// A terminal hosted by another application (docs/specs/swiftmux.md §14).
public enum GuestHost: String, Sendable {
  case vscode
  case zed
  /// An unlisted host admitted with `--allow-host`.
  case other

  /// The known guest host for a `TERM_PROGRAM` value; nil for Swiftty.
  public static func from(termProgram: String?) -> GuestHost? {
    switch termProgram {
    case "swiftty": nil
    case "vscode": .vscode
    case "zed": .zed
    default: .other
    }
  }
}

/// The guest view (docs/specs/swiftmux.md §14.4): one pane on the host's own
/// screen, with no chrome or prefix. Rows that scroll off the pane go into
/// the host's scrollback, so the host's find, selection and links work over
/// them. An observing guest takes control when the person types (§14.6).
@MainActor
public final class GuestClient {
  public typealias Outcome = TerminalClient.Outcome

  public struct Options: Sendable {
    public var host: GuestHost
    /// Write the workspace's recent history into the host's scrollback
    /// before the first screen (an existing workspace was attached).
    public var prefill: Bool
    /// History rows written per catch-up or prefill.
    public var scrollbackRows: Int
    public var escapeDelayMilliseconds: Int

    public init(
      host: GuestHost,
      prefill: Bool,
      scrollbackRows: Int = 1000,
      escapeDelayMilliseconds: Int = InputDecoder.defaultEscapeDelayMilliseconds
    ) {
      self.host = host
      self.prefill = prefill
      self.scrollbackRows = max(0, scrollbackRows)
      self.escapeDelayMilliseconds = escapeDelayMilliseconds
    }
  }

  /// Which absolute row the host screen's top line shows, for the frame
  /// geometry and history generation it was drawn with.
  struct Anchor: Equatable {
    var generation: UInt64
    var top: Int
    var columns: Int
    var rows: Int
  }

  /// What this guest is attached through.
  struct Attached {
    var id: UUID
    var connection: MuxConnection
    var attachment: AttachmentID
    var role: AttachmentRole
    var limits: MuxLimits
    var features: ServiceFeatures

    init(_ selection: MuxGatewaySession.Selection) {
      id = selection.id
      connection = selection.connection
      attachment = selection.attachment
      role = selection.role
      limits = selection.welcome.limits
      features = selection.welcome.features
    }

    init(
      connection: MuxConnection,
      attachment: AttachmentID,
      role: AttachmentRole,
      limits: MuxLimits,
      features: ServiceFeatures
    ) {
      id = UUID()
      self.connection = connection
      self.attachment = attachment
      self.role = role
      self.limits = limits
      self.features = features
    }
  }

  /// Nil for a direct service connection (tests): no takeover, recovery or
  /// reattachment as an observer.
  private let gateway: MuxGatewayConnection?
  private let session: MuxGatewaySession?
  private var selection: Attached
  private let reconnectGateway:
    (@MainActor () async throws -> MuxGatewayConnection)?
  private let options: Options
  let tty: RawTTY
  private var decoder: InputDecoder
  private var workspace: WorkspaceSnapshot
  private var frame: PaneFrame?
  private var size: (columns: Int, rows: Int)
  private var normal = GuestRenderer()
  private var alternate = GuestRenderer()
  private var outerAlternate = false
  private var anchor: Anchor?
  private var needsPrefill: Bool
  /// A history fetch is writing to the host; drawing waits for it.
  private var fetching = false
  private var outerModes: Set<Int> = []
  private var marks: MarkEmitter
  private var shownTitle: String?
  private var geometryGeneration: UInt64 = 0
  private var lastGeometry: GeometryBatch.Entry?
  private var subscribed: PaneID?
  private var redrawScheduled = false
  private var escapeTimer: DispatchWorkItem?
  /// Input typed while observing, sent once the takeover is granted.
  private var held: [DecodedInput] = []
  private var heldBytes = 0
  private var takingOver = false
  private var switching = false
  private var eventGeneration: UUID
  private var eventTask: Task<Void, Never>?
  private var sources: [any DispatchSourceProtocol] = []
  private let sourceCancellation = DispatchGroup()
  private var signalDispositions: [(Int32, sigaction)] = []
  private var continuation: CheckedContinuation<Outcome, Never>?
  private var outcome: Outcome?
  private var running = false

  public init(
    gateway: MuxGatewayConnection,
    session: MuxGatewaySession,
    selection: MuxGatewaySession.Selection,
    reconnect: (@MainActor () async throws -> MuxGatewayConnection)? = nil,
    options: Options,
    tty: RawTTY = RawTTY()
  ) {
    self.gateway = gateway
    self.session = session
    self.selection = Attached(selection)
    reconnectGateway = reconnect
    self.options = options
    self.tty = tty
    decoder = InputDecoder(
      maxPasteBytes: selection.welcome.limits.maxPasteBytes
    )
    workspace = selection.workspace
    size = tty.size
    needsPrefill = options.prefill
    eventGeneration = selection.id
    marks = MarkEmitter(host: options.host)
    Self.installTrace(tty)
  }

  /// `SWIFTTY_GUEST_TRACE=FILE` appends every byte the guest writes to
  /// the host there (diagnostics).
  private static func installTrace(_ tty: RawTTY) {
    guard let path = ProcessInfo.processInfo.environment["SWIFTTY_GUEST_TRACE"]
    else { return }
    FileManager.default.createFile(atPath: path, contents: nil)
    tty.trace = FileHandle(forWritingAtPath: path)
  }

  /// A direct attachment (tests and tools without a gateway).
  public init(
    connection: MuxConnection,
    attachment: AttachmentID,
    role: AttachmentRole = .controller,
    workspace: WorkspaceSnapshot,
    limits: MuxLimits,
    features: ServiceFeatures,
    options: Options,
    tty: RawTTY = RawTTY()
  ) {
    gateway = nil
    session = nil
    reconnectGateway = nil
    selection = Attached(
      connection: connection,
      attachment: attachment,
      role: role,
      limits: limits,
      features: features
    )
    self.options = options
    self.tty = tty
    decoder = InputDecoder(maxPasteBytes: limits.maxPasteBytes)
    self.workspace = workspace
    size = tty.size
    needsPrefill = options.prefill
    eventGeneration = selection.id
    marks = MarkEmitter(host: options.host)
  }

  private var connection: MuxConnection { selection.connection }
  private var isObserver: Bool { selection.role == .observer }
  private var limits: MuxLimits { selection.limits }
  private var supportsHistoryRows: Bool {
    selection.features.contains(.historyRows)
  }

  /// The shown pane: the zoomed pane, else the active tab's active pane.
  private var pane: PaneID? {
    guard let tab = workspace.activeTabSnapshot else { return nil }
    return tab.zoomedPane ?? tab.activePane
  }

  // MARK: Lifetime

  public func run() async -> Outcome {
    guard !running else { return .failed("guest client is already running") }
    if let outcome { return outcome }
    running = true
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        self.continuation = continuation
        guard !Task.isCancelled else {
          finish(.detached("cancelled"), detach: true)
          return
        }
        do {
          try tty.enter(alternateScreen: false)
          // The host's cursor may be anywhere; every row is rewritten.
          tty.write("\u{1B}[H")
          try installSources()
          startEvents()
          syncLayout()
          updateTitle()
        } catch { finish(.failed("\(error)"), detach: true) }
      }
    } onCancel: {
      Task { @MainActor in self.finish(.detached("cancelled"), detach: true) }
    }
  }

  private func finish(_ result: Outcome, detach: Bool) {
    guard outcome == nil else { return }
    outcome = result
    for source in sources { source.cancel() }
    sources = []
    escapeTimer?.cancel()
    eventTask?.cancel()
    let connection = connection
    let leaveAlternate = outerAlternate
    let rows = size.rows
    Task {
      await withCheckedContinuation { continuation in
        sourceCancellation.notify(queue: .main) { continuation.resume() }
      }
      if leaveAlternate { tty.write("\u{1B}[?1049l") }
      // Leave the host's cursor below the pane's content.
      tty.write("\u{1B}[\(rows);1H\r\n")
      tty.restore()
      for (sig, var disposition) in signalDispositions {
        _ = sigaction(sig, &disposition, nil)
      }
      signalDispositions = []
      await session?.close()
      if detach { await connection.detach() }
      await connection.close()
      running = false
      continuation?.resume(returning: result)
      continuation = nil
    }
  }

  private func installSources() throws {
    let read = DispatchSource.makeReadSource(
      fileDescriptor: tty.input,
      queue: .main
    )
    read.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.readInput() }
    }
    startSource(read)
    for sig in [SIGWINCH, SIGTERM, SIGHUP, SIGCONT, SIGINT, SIGQUIT] {
      var ignored = sigaction()
      ignored.__sigaction_u.__sa_handler = SIG_IGN
      sigemptyset(&ignored.sa_mask)
      var previous = sigaction()
      guard sigaction(sig, &ignored, &previous) == 0 else {
        throw POSIXFailure("sigaction")
      }
      signalDispositions.append((sig, previous))
      let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      source.setEventHandler { [weak self] in
        MainActor.assumeIsolated { self?.handleSignal(sig) }
      }
      startSource(source)
    }
  }

  private func startSource(_ source: any DispatchSourceProtocol) {
    let cancellation = sourceCancellation
    cancellation.enter()
    source.setCancelHandler { cancellation.leave() }
    source.resume()
    sources.append(source)
  }

  private func handleSignal(_ sig: Int32) {
    guard outcome == nil else { return }
    switch sig {
    case SIGWINCH:
      size = tty.size
      normal.invalidate()
      alternate.invalidate()
      syncLayout()
    case SIGCONT:
      try? tty.enter(alternateScreen: false)
      normal.invalidate()
      alternate.invalidate()
      outerModes = []
      redraw()
    default: finish(.detached("terminated by signal \(sig)"), detach: true)
    }
  }

  // MARK: Events

  private func startEvents() {
    let connection = connection
    let generation = eventGeneration
    eventTask = Task.detached { [weak self] in
      do {
        while let event = try await connection.nextEvent() {
          await self?.handle(event, generation: generation)
        }
        await self?.lost("connection closed", generation: generation)
      } catch { await self?.lost("\(error)", generation: generation) }
    }
  }

  private func handle(_ event: MuxEvent, generation: UUID) {
    guard generation == eventGeneration, outcome == nil else { return }
    switch event {
    case let .frame(frame):
      guard frame.identity.attachment == selection.attachment,
        frame.identity.pane == pane
      else { return }
      self.frame = frame
      redraw()
    case let .layout(snapshot):
      guard snapshot.id == workspace.id,
        snapshot.layoutRevision >= workspace.layoutRevision
      else { return }
      let before = pane
      workspace = snapshot
      if pane != before {
        // Another pane's history is not what the host scrolled back.
        frame = nil
        anchor = nil
        normal.invalidate()
        marks = MarkEmitter(host: options.host)
      }
      syncLayout()
      updateTitle()
    case let .title(id, title):
      if let i = workspace.panes.firstIndex(where: { $0.id == id }) {
        workspace.panes[i].title = title
      }
      if id == pane { updateTitle() }
    case let .bell(id): if id == pane { tty.write("\u{07}") }
    case let .semantics(semantics):
      guard semantics.pane == pane else { return }
      marks.update(semantics)
      tty.write(marks.preamble())
      // Marks are written after the next frame is painted: the pane sends
      // them before the frame that shows the state they describe.
      redraw()
    case let .detached(reason): displaced(reason)
    case let .paneExited(id, status, _):
      if let i = workspace.panes.firstIndex(where: { $0.id == id }) {
        workspace.panes[i].exitStatus = status
      }
    case .activity, .ready, .program, .paste, .frameUnavailable, .frameDelta,
      .automation, .workspaces, .workspaceGraph, .inbox, .clipboardRead,
      .clipboardWrite:
      break
    }
  }

  /// Another client took the lease (§14.6): keep showing the pane as an
  /// observer. Anything else that ends the attachment ends the guest.
  private func displaced(_ reason: String) {
    guard !isObserver else {
      finish(.detached(reason), detach: false)
      return
    }
    switchSelection(role: .observer, expectedLease: nil) { [weak self] ok in
      if !ok { self?.finish(.detached(reason), detach: false) }
    }
  }

  private func lost(_ reason: String, generation: UUID) {
    guard generation == eventGeneration, outcome == nil, !switching else {
      return
    }
    guard let reconnectGateway, let session else {
      finish(.lost(reason), detach: false)
      return
    }
    switching = true
    eventGeneration = UUID()
    let expected = selection.id
    let role = selection.role
    let workspaceID = workspace.id
    Task { [weak self] in
      guard let self else { return }
      do {
        let control = try await MuxGatewayRecovery.waitForWorkspace(
          workspaceID,
          reconnect: reconnectGateway,
          role: role
        )
        let selected = try await session.reconnect(
          using: control,
          selection: expected
        )
        install(selected)
      } catch { if outcome == nil { finish(.lost("\(error)"), detach: false) } }
    }
  }

  /// Reattaches the same workspace with `role`, then calls `done`.
  private func switchSelection(
    role: AttachmentRole,
    expectedLease: UInt64?,
    done: @escaping @MainActor (Bool) -> Void
  ) {
    guard !switching, outcome == nil, let session else { return done(false) }
    switching = true
    eventGeneration = UUID()
    eventTask?.cancel()
    let workspaceID = workspace.id
    Task { [weak self] in
      guard let self else { return }
      do {
        let selected = try await session.select(
          .id(workspaceID),
          role: role,
          expectedLease: expectedLease
        )
        install(selected)
        done(true)
      } catch {
        switching = false
        if outcome == nil {
          eventGeneration = selection.id
          startEvents()
        }
        done(false)
      }
    }
  }

  private func install(_ selected: MuxGatewaySession.Selection) {
    guard outcome == nil else { return }
    selection = Attached(selected)
    eventGeneration = selected.id
    workspace = selected.workspace
    decoder = InputDecoder(maxPasteBytes: limits.maxPasteBytes)
    lastGeometry = nil
    subscribed = nil
    switching = false
    startEvents()
    syncLayout()
    updateTitle()
  }

  // MARK: Layout

  private func syncLayout() {
    guard !switching, let pane else { return }
    if !isObserver {
      let entry = GeometryBatch.Entry(
        pane: pane,
        columns: min(size.columns, limits.maxColumns),
        rows: min(size.rows, limits.maxRows)
      )
      if entry != lastGeometry {
        lastGeometry = entry
        geometryGeneration += 1
        command(
          .setGeometry(
            GeometryBatch(
              layoutRevision: workspace.layoutRevision,
              generation: geometryGeneration,
              entries: [entry]
            )
          ),
          quiet: [.staleGeometry]
        )
      }
    }
    if subscribed != pane {
      subscribed = pane
      command(.setSubscriptions([pane]))
    }
    redraw()
  }

  private func command(
    _ command: MuxCommand,
    quiet: Set<MuxError.Code> = [],
    then: (@MainActor (Result<MuxReply, MuxError>) -> Void)? = nil
  ) {
    let generation = eventGeneration
    connection.enqueue(command) { [weak self] result in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.outcome == nil,
            self.eventGeneration == generation
          else { return }
          then?(result)
        }
      }
    }
  }

  private func updateTitle() {
    guard let pane else { return }
    let base = DisplayText.sanitize(
      workspace.pane(pane)?.title ?? workspace.name,
      limit: 200
    )
    let title = isObserver ? base + " (viewing)" : base
    guard title != shownTitle else { return }
    shownTitle = title
    tty.write("\u{1B}]2;\(title)\u{07}")
  }

  // MARK: Drawing

  private func redraw() {
    guard !redrawScheduled, outcome == nil else { return }
    redrawScheduled = true
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        self.redrawScheduled = false
        self.draw()
      }
    }
  }

  private func draw() {
    guard outcome == nil, !fetching, let frame else { return }
    syncModes(frame.modes)
    if frame.grid.alternateScreen {
      if !outerAlternate {
        tty.write("\u{1B}[?1049h")
        outerAlternate = true
        alternate.blank(columns: size.columns, rows: size.rows)
      }
      paint(frame, alternate: true)
      return
    }
    if outerAlternate {
      // The host restores the normal screen it saved; its baseline holds.
      tty.write("\u{1B}[?1049l")
      outerAlternate = false
    }
    let history = frame.history
    let current = Anchor(
      generation: history.generation,
      top: history.viewportTop,
      columns: frame.grid.columns,
      rows: frame.grid.rows
    )
    let fits = current.columns == size.columns && current.rows == size.rows
    if needsPrefill {
      needsPrefill = false
      prefill(current)
      return
    }
    guard let old = anchor else {
      anchor = current
      paint(frame)
      return
    }
    if old.generation != current.generation {
      if old.columns == current.columns && old.rows == current.rows {
        // Cleared or reset history: the host's copy is stale.
        tty.write("\u{1B}[3J")
        marks.reset()
      }
      // Otherwise a reflow: the host reflowed its own copy.
      anchor = current
      normal.invalidate()
      paint(frame)
      return
    }
    guard fits, old.columns == current.columns, old.rows == current.rows,
      current.top >= old.top
    else {
      anchor = current
      normal.invalidate()
      paint(frame)
      return
    }
    let scrolled = current.top - old.top
    if scrolled == 0 {
      paint(frame)
    } else if supportsHistoryRows {
      // A row may change after it was painted and before it scrolls off
      // (frames coalesce), so the rows leaving the screen are written from
      // history, over the stale ones, before they scroll into the host's
      // scrollback.
      catchUp(from: old.top, to: current)
    } else {
      // An older worker: push what was painted; rows that scrolled through
      // unseen are counted, not shown.
      let pushed = min(scrolled, size.rows)
      tty.write(
        "\u{1B}[\(size.rows);1H" + String(repeating: "\n", count: pushed)
      )
      normal.scrolled(by: pushed)
      if scrolled > size.rows {
        tty.write(
          GuestScreen.scrollback(
            [Self.notShown(scrolled - size.rows)],
            rows: size.rows
          )
        )
        normal.blank(columns: size.columns, rows: size.rows)
      }
      anchor = current
      paint(frame)
    }
  }

  private func paint(_ frame: PaneFrame, alternate: Bool = false) {
    let screen = GuestScreen.screen(
      frame,
      columns: size.columns,
      rows: size.rows
    )
    // On the normal screen each row's marks precede its text.
    var prefix: ((Int) -> String)?
    if !alternate, !frame.grid.alternateScreen, !fetching, let anchor,
      anchor.columns == size.columns, anchor.rows == size.rows
    {
      let shown = anchor.top + frame.cursor.y
      prefix = { [unowned self] y in
        self.marks.marks(forRow: anchor.top + y, shown: shown)
      }
    }
    let bytes =
      alternate
      ? self.alternate.update(to: screen)
      : normal.update(to: screen, prefix: prefix)
    let wrote = tty.write(bytes)
    switch (alternate, wrote) {
    case (true, true): self.alternate.commit(screen)
    case (true, false): self.alternate.invalidate()
    case (false, true): normal.commit(screen)
    case (false, false): normal.invalidate()
    }
    if !alternate, !frame.grid.alternateScreen, let row = emitScreenMarks() {
      // Hosts read a command's output from the bytes after its C mark
      // (VS Code's `execution.read()`), and rows already painted came
      // before it: write them again after the mark, then any D.
      normal.forget(rowsFrom: row)
      paint(frame)
    }
  }

  /// Marks for rows on the host's normal screen, then the cursor back.
  /// Returns the first screen row a C mark was written on: its rows must
  /// be written again, and the newest command's D waits for that.
  @discardableResult
  private func emitScreenMarks() -> Int? {
    guard !fetching, !outerAlternate, let anchor, let frame,
      !frame.grid.alternateScreen, anchor.columns == size.columns,
      anchor.rows == size.rows
    else { return nil }
    var out = ""
    var output: Int?
    let shown = anchor.top + frame.cursor.y
    for y in 0 ..< size.rows {
      let sequences = marks.marks(forRow: anchor.top + y, shown: shown)
      if !sequences.isEmpty { out += "\u{1B}[\(y + 1);1H" + sequences }
      if sequences.contains(";C\u{07}") {
        // Later marks (this command's D, the next prompt) follow the
        // repainted output.
        output = y
        break
      }
    }
    let c = frame.cursor
    let cursor =
      "\u{1B}[\(min(c.y, size.rows - 1) + 1);\(min(c.x, size.columns - 1) + 1)H"
    if let output {
      tty.write(out + cursor)
      return output
    }
    let trailing = marks.trailing(shown: shown)
    if !trailing.isEmpty { out += cursor + trailing }
    guard !out.isEmpty else { return nil }
    tty.write(out + cursor)
    return nil
  }

  /// The program's mouse and focus modes, mirrored on the host.
  private func syncModes(_ modes: SupportedViewModes) {
    var wanted: Set<Int> = []
    if modes.contains(.mouseTracking) {
      wanted.formUnion([1000, 1006])
      if modes.contains(.mouseButtonMotion) { wanted.insert(1002) }
      if modes.contains(.mouseAnyMotion) { wanted.insert(1003) }
    }
    if modes.contains(.focusEvents) { wanted.insert(1004) }
    guard wanted != outerModes else { return }
    var out = ""
    for mode in outerModes.subtracting(wanted).sorted() {
      out += "\u{1B}[?\(mode)l"
    }
    for mode in wanted.subtracting(outerModes).sorted() {
      out += "\u{1B}[?\(mode)h"
    }
    outerModes = wanted
    tty.write(out)
  }

  // MARK: Scrollback

  /// Replaces whatever the host kept with the workspace's own history.
  private func prefill(_ current: Anchor) {
    tty.write("\u{1B}[H\u{1B}[2J\u{1B}[3J")
    marks.reset()
    tty.write(marks.preamble())
    normal.blank(columns: size.columns, rows: size.rows)
    guard supportsHistoryRows else {
      anchor = current
      paint(frame!)
      return
    }
    let first = max(
      frame?.history.firstRow ?? current.top,
      current.top - options.scrollbackRows
    )
    catchUp(from: first, to: current, marker: false)
  }

  /// Writes history rows `start ..< target.top` into the host's scrollback
  /// (the host screen is blank), then draws the newest frame.
  private func catchUp(from start: Int, to target: Anchor, marker: Bool = true)
  {
    var from = start
    let missing = target.top - from
    var lead: [([ScreenCell], Int?)] = []
    if missing > options.scrollbackRows {
      if marker {
        lead.append((Self.notShown(missing - options.scrollbackRows), nil))
      }
      from = target.top - options.scrollbackRows
    }
    guard from < target.top, supportsHistoryRows, let pane else {
      if from < target.top, marker {
        lead.append((Self.notShown(target.top - from), nil))
      }
      write(lead)
      finishCatchUp(target)
      return
    }
    fetching = true
    let generation = eventGeneration
    let connection = connection
    Task { [weak self] in
      var lines = lead
      var next = from
      var failed = 0
      while next < target.top {
        let count = min(HistoryRows.maxRows, target.top - next)
        guard
          case let .historyRows(page)? = try? await connection.execute(
            .historyRows(
              pane: pane,
              generation: target.generation,
              first: next,
              count: count
            )
          ), let output = try? SavedOutput(decoding: page.output),
          !output.rows.isEmpty
        else {
          failed = target.top - next
          break
        }
        let first = page.first
        lines += GuestScreen.rows(output).enumerated().map { ($1, first + $0) }
        next = page.first + output.rows.count
      }
      if failed > 0 { lines.append((Self.notShown(failed), nil)) }
      guard let self, self.outcome == nil, self.eventGeneration == generation
      else { return }
      self.write(lines)
      self.finishCatchUp(target)
    }
  }

  /// Writes `lines` over the host screen from its top and scrolls them
  /// into the scrollback. Fewer lines than the screen leave the rest of
  /// what was painted, moved up; more leave the screen blank.
  private func write(_ lines: [([ScreenCell], Int?)]) {
    guard !lines.isEmpty else { return }
    var start = 0
    while start < lines.count {
      let end = min(lines.count, start + 512)
      let batch = lines[start ..< end]
      tty.write(
        GuestScreen.scrollback(
          batch.map(\.0),
          rows: size.rows,
          prefixes: batch.map { $0.1.map { marks.marks(forRow: $0) } ?? "" }
        )
      )
      start = end
    }
    if lines.count < size.rows {
      normal.scrolled(by: lines.count)
    } else {
      normal.blank(columns: size.columns, rows: size.rows)
    }
  }

  /// Keep fetching until the newest frame's top is reached, then paint.
  private func finishCatchUp(_ target: Anchor) {
    fetching = false
    if let frame, !frame.grid.alternateScreen,
      frame.history.generation == target.generation,
      frame.history.viewportTop > target.top,
      frame.grid.columns == target.columns, frame.grid.rows == target.rows
    {
      catchUp(
        from: target.top,
        to: Anchor(
          generation: target.generation,
          top: frame.history.viewportTop,
          columns: target.columns,
          rows: target.rows
        )
      )
      return
    }
    anchor = target
    draw()
  }

  static func notShown(_ count: Int) -> [ScreenCell] {
    let style = OuterStyle(flags: OuterStyle.faint)
    return "… \(count) lines not shown"
      .map { ScreenCell(text: String($0), style: style) }
  }

  // MARK: Input

  private func readInput() {
    guard outcome == nil else { return }
    guard let bytes = tty.read() else {
      finish(.detached("terminal closed"), detach: true)
      return
    }
    guard !bytes.isEmpty else { return }
    for input in decoder.feed(bytes) { send(input) }
    escapeTimer?.cancel()
    if decoder.hasPending {
      let work = DispatchWorkItem { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          for input in self.decoder.flushPending() { self.send(input) }
        }
      }
      escapeTimer = work
      DispatchQueue.main.asyncAfter(
        deadline: .now() + .milliseconds(options.escapeDelayMilliseconds),
        execute: work
      )
    }
  }

  /// Limits on input held while a takeover is pending (§14.6).
  static let maxHeldBytes = 64 << 10
  static let maxHoldSeconds = 1.0

  private func send(_ input: DecodedInput) {
    if case .reply = input { return }
    guard !isObserver, !switching else {
      hold(input)
      return
    }
    deliver(input)
  }

  private func deliver(_ input: DecodedInput) {
    guard let pane, workspace.pane(pane)?.exitStatus == nil else { return }
    let modes = frame?.modes ?? []
    switch input {
    case let .text(text): connection.enqueue(.text(text), to: pane)
    case let .key(key, modifiers):
      connection.enqueue(.key(key, modifiers), to: pane)
    case let .paste(text, truncated):
      // A partial paste could run a different command than the one copied.
      guard !truncated else {
        tty.write("\u{07}")
        return
      }
      connection.enqueuePaste(text, to: pane)
    case let .mouse(mouse):
      guard modes.contains(.mouseTracking) else { return }
      connection.enqueue(.mouse(mouse), to: pane)
    case let .focus(focused):
      guard modes.contains(.focusEvents) else { return }
      connection.enqueue(.focus(focused), to: pane)
    case .reply: break
    }
  }

  /// Typing in an observing guest is the person's explicit intent to take
  /// control: the input waits for the takeover and is never replayed after
  /// it fails.
  private func hold(_ input: DecodedInput) {
    // Focus and motion alone never take control.
    if case .focus = input { return }
    if case let .mouse(m) = input, m.action == .motion { return }
    let bytes: Int =
      switch input {
      case let .text(s), let .paste(s, _): s.utf8.count
      default: 16
      }
    guard heldBytes + bytes <= Self.maxHeldBytes else { return }
    held.append(input)
    heldBytes += bytes
    guard isObserver, !takingOver, !switching else { return }
    guard let gateway else {
      // No gateway to take control through.
      held = []
      heldBytes = 0
      tty.write("\u{07}")
      return
    }
    takingOver = true
    let workspaceID = workspace.id
    let started = ContinuousClock.now
    Task { [weak self] in
      guard let self else { return }
      let generation = try? await gateway.listWorkspaces()
        .first { $0.workspace == workspaceID }?
        .summary?
        .leaseGeneration
      switchSelection(role: .controller, expectedLease: generation) {
        [weak self] ok in
        guard let self else { return }
        takingOver = false
        let input = held
        held = []
        heldBytes = 0
        let late = ContinuousClock.now - started > .seconds(Self.maxHoldSeconds)
        guard ok, !late else {
          tty.write("\u{07}")
          return
        }
        for item in input { deliver(item) }
      }
    }
  }
}
