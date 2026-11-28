import Foundation
import MuxNavigation
import Observation
import SSHClient
import ScreenProtocol
import SessionCore
import SwiftMuxProtocol
import Synchronization
import TerminalSurface

/// Metadata operations shared by authenticated roaming services.
protocol RoamingAttentionMetadataService: AttentionService {
  func metadata(
    _ request: AttentionRequest
  ) async throws(AttentionServiceError) -> HostMetadata
}

/// Attention metadata for roaming hosts over the SSH bootstrap channel
/// (spec.inbox.md §3, §9): host-key check and authentication first, then
/// lease-free `attention` requests to the SwiftMux service. Opening a pane
/// goes through the ordinary roaming attachment, with explicit takeover.
struct RoamingAttentionConnector: AttentionServiceConnector {
  let model: RoamingAppModel
  var interactive = true
  /// Report SSH failures by stage (host key, sign-in, reachability)
  /// instead of collapsing them, for screens that explain one host.
  var detailedErrors = false
  /// A chooser retains the host it showed instead of resolving a new selection.
  var selection: HostMutationContext?

  @MainActor
  func connect(
    to host: NavigationHost
  ) async throws(AttentionServiceError) -> any AttentionService {
    let profile: HostProfile
    if let selection {
      guard selection.id == host.id, model.hostMutationIsCurrent(selection),
        let selected = selection.original
      else { throw .other(RoamingAppModel.hostChangedMessage) }
      profile = selected
    } else {
      guard let current = model.hosts.first(where: { $0.id == host.id }) else {
        throw .notFound
      }
      profile = current
    }
    let connection: SSHConnection
    do {
      connection = try await model.ssh.connect(
        profile,
        interactive: interactive
      )
    } catch { throw detailedErrors ? Self.describe(error) : Self.map(error) }
    return RoamingAttentionService(
      model: model,
      host: profile,
      connection: connection
    )
  }

  /// The SSH stage and its nonsecret explanation.
  static func describe(_ error: SSHAccessError) -> AttentionServiceError {
    let message = String(
      localized: "\(error.title). \(error.detail)",
      bundle: #bundle
    )
    return error == .unreachable ? .offline(message) : .other(message)
  }

  static func map(_ error: SSHAccessError) -> AttentionServiceError {
    switch error {
    case .cancelled: .other("Sign-in was cancelled.")
    case .hostKeyChanged, .hostKeyRejected, .hostKeyMismatch,
      .trustStoreUnavailable, .keyUnavailable,
      .unsupportedAuthMethod, .authenticationFailed:
      .unauthorized
    default: .offline("The Mac could not be reached.")
    }
  }
}

/// One authenticated SSH connection; each request is a no-PTY exec of the
/// fixed bootstrap helper.
final class RoamingAttentionService: RoamingAttentionMetadataService, Sendable {
  private let model: RoamingAppModel
  private let host: HostProfile
  private let connection: SSHConnection
  private let helperPath: String

  init(
    model: RoamingAppModel,
    host: HostProfile,
    connection: SSHConnection,
    helperPath: String = defaultHelperPath
  ) {
    self.model = model
    self.host = host
    self.connection = connection
    self.helperPath = helperPath
  }

  func metadata(
    _ request: AttentionRequest
  ) async throws(AttentionServiceError) -> HostMetadata {
    let response: BootstrapResponse
    do {
      response = try await connection.runBootstrap(
        helperPath: helperPath,
        request: BootstrapRequest(
          operation: .attention,
          attention: request,
          referenceEpochs: true
        )
      )
    } catch { throw .offline("The Mac's SwiftMux service did not answer.") }
    switch response {
    case let .metadata(metadata): return metadata
    case .failure(.unknownSession): throw .notFound
    case .failure(.agentUnavailable):
      throw .offline("Roaming is not enabled in SwiftMux on this Mac.")
    case .failure(.unsupportedVersion), .failure(.malformed):
      throw .unsupported(
        "This Mac's SwiftMux does not serve attention metadata."
      )
    default: throw .other("Unexpected reply from the Mac.")
    }
  }

  func serviceEpoch() async throws(AttentionServiceError)
    -> SwiftMuxProtocol.ServerInstanceID
  { try await metadata(.workspaces).serviceEpoch }

  /// A durable host (`referenceEpochs`) sends a reference only to the
  /// worker of its epoch, so that epoch answers; an older host has one.
  func serviceEpoch(
    for reference: AttentionReference
  ) async throws(AttentionServiceError) -> SwiftMuxProtocol.ServerInstanceID {
    let metadata = try await metadata(.workspaces)
    return metadata.referenceEpochs == true
      ? reference.source.serviceEpoch : metadata.serviceEpoch
  }

  func locate(
    _ reference: AttentionReference
  ) async throws(AttentionServiceError) -> AttentionLocation {
    let metadata = try await metadata(.locate(reference))
    // A durable host's routing is the epoch check: no worker of the
    // reference's epoch answers `missing`.
    guard
      metadata.referenceEpochs == true
        || metadata.serviceEpoch == reference.source.serviceEpoch
    else { throw .serviceRestarted }
    guard var location = metadata.location else { throw .notFound }
    // The service reports any holder; this app's own attachment to the
    // workspace is not "elsewhere".
    if let workspace = location.workspace, await ownsWorkspace(workspace) {
      location.leaseHeldElsewhere = false
    }
    return location
  }

  func leaseState(
    of workspace: WorkspaceID
  ) async throws(AttentionServiceError) -> LeaseState {
    guard
      let summary = try await metadata(.workspaces).workspaces?
        .first(where: { $0.id == workspace })
    else { throw .notFound }
    return LeaseState(
      generation: summary.leaseGeneration,
      holder: summary.leaseHolder
    )
  }

  func open(
    _ target: PaneTarget,
    takeover expectedLease: UInt64?
  ) async throws(AttentionServiceError) {
    guard
      let summary = try await metadata(.workspaces).workspaces?
        .first(where: { $0.id == target.workspace })
    else { throw .notFound }
    var lease = expectedLease
    if summary.isAttached {
      if await ownsWorkspace(target.workspace) {
        // Replacing this app's own attachment is not a takeover prompt.
        lease = summary.leaseGeneration
      } else if let expected = expectedLease {
        guard expected == summary.leaseGeneration else { throw .leaseChanged }
      } else {
        throw .leaseHeld
      }
    } else {
      lease = nil
    }
    let host = host
    let failure: AttentionServiceError? = await MainActor.run {
      guard !Task.isCancelled, connection.isActive else {
        return .other("Opening was cancelled.")
      }
      guard model.hosts.contains(host) else { return .notFound }
      model.reveal(
        host,
        workspace: SessionID(target.workspace),
        target: ResumeTarget(pane: target.pane, expectedLease: lease)
      )
      return nil
    }
    if let failure { throw failure }
  }

  func markSeen(
    _ reference: AttentionReference
  ) async throws(AttentionServiceError) {
    _ = try await metadata(.markSeen(reference))
  }

  func close() async { await connection.close() }

  @MainActor
  private func ownsWorkspace(_ workspace: WorkspaceID) -> Bool {
    guard let session = model.activeSession, session.host.id == host.id,
      session.kind == .roaming
    else { return false }
    return session.sessionID == SessionID(workspace)
  }
}

// MARK: Inbox across configured hosts

/// A host whose inbox is listed beside the saved remote hosts: the native
/// Mac app's own SwiftMux gateway (spec.inbox.md §3.5). Its connector must
/// yield an `AttentionInboxService`; it never prompts, so every refresh
/// reads it.
public struct LocalAttentionSource: Sendable {
  public let host: NavigationHost
  public let connector: any AttentionServiceConnector

  public init(host: NavigationHost, connector: any AttentionServiceConnector) {
    self.host = host
    self.connector = connector
  }
}

/// The one attention inbox: every configured Mac's, plus this Mac's own
/// in the native app (`LocalAttentionSource`), keyed by `(host, service
/// epoch, occurrence)` (spec.inbox.md §3.5, §3.6). Remote hosts are
/// fetched on demand over SSH; the local source is reread whenever the
/// app learns its inbox changed.
@MainActor
@Observable
public final class RoamingInboxModel {
  /// Per-instance observations for diagnosing asynchronous refresh boundaries.
  /// Contains identities and phases only, never host credentials or item text.
  nonisolated enum RefreshPhase: String, Sendable {
    case scheduled, workerStarted, connected, pageReceived, snapshotRead
    case retirementStarted, retirementReturned, retirementJoined, hostLoaded
    case published, readFailed, superseded
  }

  /// Replacement and a late worker share one asynchronous retirement.
  nonisolated private final class ServiceLifetime: Sendable {
    let service: any AttentionService
    private let closing = Mutex<Task<Void, Never>?>(nil)
    private let observe: (@Sendable (RefreshPhase) -> Void)?

    init(
      _ service: any AttentionService,
      observe: (@Sendable (RefreshPhase) -> Void)?
    ) {
      self.service = service
      self.observe = observe
    }

    func close() async {
      let task = closing.withLock { slot -> Task<Void, Never> in
        if let existing = slot { return existing }
        let created = Task { [service, observe] in
          observe?(.retirementStarted)
          await service.close()
          observe?(.retirementReturned)
        }
        slot = created
        return created
      }
      await task.value
    }
  }

  private struct RefreshGate: Sendable {
    var generation = UUID()
    var service: ServiceLifetime?
  }

  nonisolated private static let maxEntriesPerHost = 10_000
  nonisolated static let hostUpdateRequired =
    "Update SwiftMux on this Mac to list its inbox."
  nonisolated private static let maxPagesPerSection = 100
  public nonisolated struct Entry: Identifiable, Hashable, Sendable {
    public let host: NavigationHost
    public let item: AttentionItem
    /// Sanitized once here rather than on every inbox redraw.
    let title: String?
    let appName: String?
    public var id: String {
      "\(host.id)/\(item.source.serviceEpoch)/\(item.occurrence)"
    }

    init(host: NavigationHost, item: AttentionItem) {
      self.host = host
      self.item = item
      title = AttentionPresentation.plain(
        item.status.title ?? item.status.message
      )
      appName = AttentionPresentation.plain(item.status.app)
    }
  }

  public enum HostState: Equatable, Sendable {
    case loading
    case loaded(InboxCounts)
    case failed(String)
  }

  /// Every host's entries, newest first.
  public private(set) var entries: [Entry] = [] {
    didSet {
      needsYouEntries = entries.filter { $0.item.category != .result }
      resultEntries = entries.filter { $0.item.category == .result }
    }
  }
  /// The saved remote hosts' entries.
  @ObservationIgnored
  private var remoteEntries: [Entry] = [] { didSet { mergeEntries() } }
  /// The local source's entries.
  @ObservationIgnored
  private var localEntries: [Entry] = [] { didSet { mergeEntries() } }
  /// `entries` split by section, cached so the inbox does not filter up
  /// to 10,000 entries per host on every redraw.
  private(set) var needsYouEntries: [Entry] = []
  private(set) var resultEntries: [Entry] = []
  public private(set) var hostStates: [UUID: HostState] = [:]
  public private(set) var refreshedAt: Date?
  /// The saved hosts' app model; nil until the app first needs remote
  /// hosts (the native Mac app reads only this Mac until then).
  @ObservationIgnored
  private var model: RoamingAppModel?
  /// This Mac's own inbox, in the native app.
  @ObservationIgnored
  public let local: LocalAttentionSource?
  /// Opens an entry instead of this scene's link navigator: the native Mac
  /// app sends local entries to its workspace windows and remote ones to
  /// its Remote Hosts window.
  @ObservationIgnored
  public var openDestination: (@MainActor (AttentionDestination) -> Void)?
  @ObservationIgnored
  private var localRefresh: Task<Void, Never>?
  @ObservationIgnored
  private var localGeneration = UUID()
  @ObservationIgnored
  private var refreshing: Task<Void, Never>?
  @ObservationIgnored
  private var generation = UUID()
  @ObservationIgnored
  nonisolated private let refreshGate = Mutex(RefreshGate())
  @ObservationIgnored
  private var fetchedProfiles: [UUID: HostProfile] = [:]
  @ObservationIgnored
  private let customConnectorFactory:
    (@MainActor (Bool) -> any AttentionServiceConnector)?
  @ObservationIgnored
  private let observeRefresh: (@Sendable (UUID, UUID?, RefreshPhase) -> Void)?
  /// Entries whose `markSeen` was sent (or is pending), so showing one
  /// again sends nothing.
  @ObservationIgnored
  private var seenSent: Set<String> = []
  @ObservationIgnored
  private var pendingSeen: [Entry] = []
  @ObservationIgnored
  private var seenFlush: Task<Void, Never>?
  /// Rows shown together are marked seen in one batch per host.
  nonisolated static let seenDelay: Duration = .milliseconds(250)

  init(
    model: RoamingAppModel?,
    local: LocalAttentionSource? = nil,
    connectorFactory: (@MainActor (Bool) -> any AttentionServiceConnector)? =
      nil,
    observeRefresh: (@Sendable (UUID, UUID?, RefreshPhase) -> Void)? = nil
  ) {
    self.model = model
    self.local = local
    self.observeRefresh = observeRefresh
    customConnectorFactory = connectorFactory
  }

  /// The native Mac app's inbox: this Mac first, remote hosts once
  /// `attach` supplies their model.
  public convenience init(local: LocalAttentionSource) {
    self.init(model: nil, local: local)
  }

  /// Adds the saved remote hosts (once; a later model is ignored).
  public func attach(_ model: RoamingAppModel) {
    guard self.model == nil else { return }
    self.model = model
  }

  private func connectorFactory(
    _ interactive: Bool
  ) -> any AttentionServiceConnector {
    if let customConnectorFactory { return customConnectorFactory(interactive) }
    guard let model else {
      return UnavailableAttentionConnector(reason: "No saved hosts.")
    }
    return RoamingAttentionConnector(model: model, interactive: interactive)
  }

  private func mergeEntries() {
    entries = (localEntries + remoteEntries)
      .sorted { $0.item.updatedAt > $1.item.updatedAt }
    // Only listed, still-unseen entries need remembering.
    if !seenSent.isEmpty {
      let unseen = Set(entries.lazy.filter { !$0.item.seen }.map(\.id))
      seenSent.formIntersection(unseen.union(pendingSeen.map(\.id)))
    }
  }

  public var needsYouCount: Int { total(\.needsYou) }
  public var resultsCount: Int { total(\.results) }

  private func total(_ count: KeyPath<InboxCounts, Int>) -> Int {
    hostStates.values.reduce(0) { total, state in
      if case let .loaded(counts) = state {
        total + counts[keyPath: count]
      } else {
        total
      }
    }
  }

  /// Hosts whose last read failed, this Mac first, with their reason.
  public var hostProblems: [(id: UUID, name: String, reason: String)] {
    var hosts = model?.hosts.map { (id: $0.id, name: $0.nickname) } ?? []
    if let local { hosts.insert((local.host.id, local.host.name), at: 0) }
    return hosts.compactMap { host in
      guard case let .failed(reason) = hostStates[host.id] else { return nil }
      return (host.id, host.name, reason)
    }
  }

  private func isLocal(_ id: UUID) -> Bool { local?.host.id == id }

  /// Fetches the needs-you and results sections from every host. Hosts
  /// that fail keep their own error; others still load. A background
  /// (non-interactive) refresh skips password hosts so it never prompts.
  @discardableResult
  public func refresh(
    interactive: Bool = true,
    hostIDs: Set<UUID>? = nil
  ) -> Task<Void, Never> {
    let wantsLocal = local.map { hostIDs?.contains($0.host.id) ?? true } ?? false
    let localTask = wantsLocal ? refreshLocal() : nil
    let wantsRemote = hostIDs.map { $0.contains { !isLocal($0) } } ?? true
    guard let model, wantsRemote else { return localTask ?? Task {} }
    let remote = refreshRemote(model, interactive: interactive, hostIDs: hostIDs)
    guard let localTask else { return remote }
    return Task {
      await remote.value
      await localTask.value
    }
  }

  private func refreshRemote(
    _ model: RoamingAppModel,
    interactive: Bool,
    hostIDs: Set<UUID>?
  ) -> Task<Void, Never> {
    refreshing?.cancel()
    let generation = UUID()
    self.generation = generation
    let previousService = refreshGate.withLock { gate in
      let previous = gate.service
      gate.service = nil
      gate.generation = generation
      return previous
    }
    if let previousService {
      Task.detached(priority: .userInitiated) { await previousService.close() }
    }
    if model.hosts.isEmpty { model.load() }
    let configured = Dictionary(
      uniqueKeysWithValues: model.hosts.map { ($0.id, $0) }
    )
    // Discard deleted or edited host snapshots before retaining skipped hosts.
    remoteEntries = remoteEntries.filter {
      configured[$0.host.id] != nil
        && fetchedProfiles[$0.host.id] == configured[$0.host.id]
    }
    hostStates = hostStates.filter {
      isLocal($0.key)
        || (configured[$0.key] != nil
          && fetchedProfiles[$0.key] == configured[$0.key])
    }
    fetchedProfiles = configured
    let profiles = model.hosts.filter {
      (interactive || $0.auth != .password)
        && (hostIDs?.contains($0.id) ?? true)
    }
    let selected = Set(profiles.map(\.id))
    let retained = remoteEntries.filter { !selected.contains($0.host.id) }
    for profile in profiles { hostStates[profile.id] = .loading }
    let connector = connectorFactory(interactive)
    let observe = observeRefresh
    observe?(generation, nil, .scheduled)
    let task = Self.startRefresh(
      model: self,
      generation: generation,
      profiles: profiles,
      retained: retained,
      configured: configured,
      connector: connector,
      observe: observe
    )
    refreshing = task
    return task
  }

  /// The page loop must not resume on the main actor. A metadata reply that
  /// waits for that actor missed the two-second publication predicate while
  /// the actor was busy; one hop publishes the finished snapshot.
  nonisolated private static func startRefresh(
    model: RoamingInboxModel,
    generation: UUID,
    profiles: [HostProfile],
    retained: [Entry],
    configured: [UUID: HostProfile],
    connector: any AttentionServiceConnector,
    observe: (@Sendable (UUID, UUID?, RefreshPhase) -> Void)?
  ) -> Task<Void, Never> {
    Task.detached(priority: .userInitiated) {
      await model.performRefresh(
        generation: generation,
        profiles: profiles,
        retained: retained,
        configured: configured,
        connector: connector,
        observe: observe
      )
    }
  }

  nonisolated private func performRefresh(
    generation: UUID,
    profiles: [HostProfile],
    retained: [Entry],
    configured: [UUID: HostProfile],
    connector: any AttentionServiceConnector,
    observe: (@Sendable (UUID, UUID?, RefreshPhase) -> Void)?
  ) async {
    observe?(generation, nil, .workerStarted)
    var collected = retained
    var failures: [(HostProfile, NavigationHost, String)] = []
    var loaded: [(HostProfile, NavigationHost, [Entry], InboxCounts)] = []
    for profile in profiles {
      guard isCurrent(generation) else { return }
      let host = NavigationHost(id: profile.id, name: profile.nickname)
      let service: any AttentionService
      do throws(AttentionServiceError) {
        service = try await connector.connect(to: host)
      } catch {
        guard isCurrent(generation) else { return }
        failures.append((profile, host, Self.describe(error)))
        continue
      }
      observe?(generation, host.id, .connected)
      guard isCurrent(generation) else {
        observe?(generation, host.id, .superseded)
        await service.close()
        return
      }
      let observer: (@Sendable (RefreshPhase) -> Void)?
      if let observe {
        observer = { phase in observe(generation, host.id, phase) }
      } else {
        observer = nil
      }
      let lifetime = ServiceLifetime(service, observe: observer)
      guard install(lifetime, generation: generation) else {
        observe?(generation, host.id, .superseded)
        await lifetime.close()
        return
      }
      do throws(AttentionServiceError) {
        let snapshot = try await Self.readInbox(
          service,
          host: host,
          isLocal: false,
          observe: observer
        )
        observe?(generation, host.id, .snapshotRead)
        await lifetime.close()
        clearInstalled(lifetime)
        observe?(generation, host.id, .retirementJoined)
        guard isCurrent(generation) else {
          observe?(generation, host.id, .superseded)
          return
        }
        loaded.append((profile, host, snapshot.entries, snapshot.counts))
        collected += snapshot.entries
      } catch {
        observe?(generation, host.id, .readFailed)
        await lifetime.close()
        clearInstalled(lifetime)
        observe?(generation, host.id, .retirementJoined)
        guard isCurrent(generation) else { return }
        failures.append((profile, host, Self.describe(error)))
      }
    }
    guard isCurrent(generation) else { return }
    let publishEntries = collected
    let publishFailures = failures
    let publishLoaded = loaded
    await MainActor.run {
      guard self.ownsRefresh(generation) else { return }
      let hosts = self.model?.hosts ?? []
      let current = Dictionary(
        uniqueKeysWithValues: hosts.map { ($0.id, $0) }
      )
      for (profile, host, message) in publishFailures
      where hosts.contains(profile) {
        self.hostStates[host.id] = .failed(message)
      }
      for (profile, host, _, counts) in publishLoaded
      where hosts.contains(profile) {
        self.hostStates[host.id] = .loaded(counts)
        observe?(generation, host.id, .hostLoaded)
      }
      var seen = Set<String>()
      self.remoteEntries =
        publishEntries.filter {
          configured[$0.host.id] == current[$0.host.id]
            && current[$0.host.id] != nil && seen.insert($0.id).inserted
        }
        .sorted { $0.item.updatedAt > $1.item.updatedAt }
      self.hostStates = self.hostStates.filter {
        self.isLocal($0.key)
          || (configured[$0.key] == current[$0.key] && current[$0.key] != nil)
      }
      self.refreshedAt = .now
      self.refreshing = nil
      observe?(generation, nil, .published)
      self.model?.onAttentionSummaries?(self.summaries)
    }
  }

  nonisolated private func isCurrent(_ generation: UUID) -> Bool {
    refreshGate.withLock { $0.generation } == generation && !Task.isCancelled
  }

  nonisolated private func install(
    _ lifetime: ServiceLifetime,
    generation: UUID
  ) -> Bool {
    refreshGate.withLock { gate in
      guard gate.generation == generation else { return false }
      gate.service = lifetime
      return true
    }
  }

  nonisolated private func clearInstalled(_ lifetime: ServiceLifetime) {
    refreshGate.withLock { gate in
      if gate.service === lifetime { gate.service = nil }
    }
  }

  private func ownsRefresh(_ generation: UUID) -> Bool {
    self.generation == generation && !Task.isCancelled
  }

  /// Follow opaque cursors with finite work and memory: both sections,
  /// for any host (a remote Mac over its metadata channel, or this Mac's
  /// gateway). Nonisolated so each reply resumes without waiting for the
  /// main actor. A host's snapshot is published only after both sections
  /// finish successfully.
  nonisolated private static func readInbox(
    _ service: any AttentionService,
    host: NavigationHost,
    isLocal: Bool,
    observe: (@Sendable (RefreshPhase) -> Void)? = nil
  ) async throws(AttentionServiceError) -> (
    entries: [Entry], counts: InboxCounts
  ) {
    let subject = isLocal ? "This Mac" : "The Mac"
    let metadata = service as? any RoamingAttentionMetadataService
    let inbox = service as? any AttentionInboxService
    guard metadata != nil || inbox != nil else {
      throw .unsupported("This host cannot serve inbox metadata.")
    }
    var epoch: SwiftMuxProtocol.ServerInstanceID?
    /// A metadata host keeps one `serviceEpoch` across a refresh's pages.
    /// Each item of a durable host names its own worker's epoch; a host
    /// without `referenceEpochs` has one, and an older durable host whose
    /// items name others cannot route this client's references.
    func page(_ query: InboxQuery) async throws(AttentionServiceError)
      -> InboxPage
    {
      guard let metadata else { return try await inbox!.inbox(query) }
      let reply = try await metadata.metadata(.inbox(query))
      if let epoch, epoch != reply.serviceEpoch { throw .serviceRestarted }
      epoch = reply.serviceEpoch
      guard let page = reply.inbox else {
        throw .other("\(subject) returned an invalid inbox page.")
      }
      guard
        reply.referenceEpochs == true
          || page.items.allSatisfy({
            $0.source.serviceEpoch == reply.serviceEpoch
          })
      else { throw .unsupported(hostUpdateRequired) }
      return page
    }
    var entries: [Entry] = []
    var counts = InboxCounts()
    var textBytes = 0
    for section in [InboxQuery.Section.needsYou, .results] {
      var cursor: String?
      var visited: Set<String> = []
      var pages = 0
      repeat {
        guard !Task.isCancelled else { throw .other("Refresh cancelled.") }
        guard pages < maxPagesPerSection else {
          throw .other("\(subject)'s inbox exceeded the download limit.")
        }
        let page = try await page(InboxQuery(section: section, cursor: cursor))
        observe?(.pageReceived)
        guard page.items.count <= MuxLimits.standard.inboxPageSize,
          (0 ... maxEntriesPerHost).contains(page.counts.needsYou),
          (0 ... maxEntriesPerHost).contains(page.counts.results)
        else { throw .other("\(subject) returned an invalid inbox page.") }
        guard page.items.count <= maxEntriesPerHost - entries.count else {
          throw .other("\(subject)'s inbox exceeded the download limit.")
        }
        for item in page.items {
          let cost =
            256
            + [
              item.source.recordPath, item.status.source.recordPath,
              item.status.app, item.status.title, item.status.message,
            ]
            .compactMap { $0 }.reduce(0) { $0 + $1.utf8.count }
          guard cost <= MuxLimits.standard.statusTextBytes - textBytes else {
            throw .other("\(subject)'s inbox exceeded the download limit.")
          }
          textBytes += cost
        }
        entries += page.items.map { Entry(host: host, item: $0) }
        if section == .needsYou {
          counts.needsYou = page.counts.needsYou
        } else {
          counts.results = page.counts.results
        }
        pages += 1
        cursor = page.nextCursor
        if let cursor {
          guard !cursor.isEmpty, cursor.utf8.count <= 256,
            visited.insert(cursor).inserted
          else { throw .other("\(subject) returned an invalid inbox cursor.") }
        }
      } while cursor != nil
    }
    var seen = Set<String>()
    return (entries.filter { seen.insert($0.id).inserted }, counts)
  }

  /// Redacted summaries for the watch: no message text.
  var summaries: [AttentionSummary] {
    entries.prefix(20)
      .map { entry in
        let counts: InboxCounts =
          if case let .loaded(counts) = hostStates[entry.host.id] {
            counts
          } else { InboxCounts() }
        // The locator lets the watch hand off to this device; it carries
        // identifiers only.
        return AttentionSummary(
          item: entry.item,
          counts: counts,
          policy: .redacted,
          destination: destination(for: entry)
        )
      }
  }

  /// The typed destination for an entry, for the link navigator.
  public func destination(for entry: Entry) -> AttentionDestination {
    AttentionDestination(hostProfileID: entry.host.id, item: entry.item)
  }

  /// Opens `entry` through `openDestination`, or else `router`.
  func open(_ entry: Entry, router: AttentionRouter?) {
    let destination = destination(for: entry)
    if let openDestination {
      openDestination(destination)
    } else {
      router?.open(destination)
    }
  }

  /// The connector for an entry's host (this Mac's own source, or a
  /// saved remote host's) and the remote profile it was resolved from.
  private func connector(
    for hostID: UUID,
    interactive: Bool
  ) -> (connector: any AttentionServiceConnector, profile: HostProfile?)? {
    if let local, isLocal(hostID) { return (local.connector, nil) }
    guard let profile = model?.hosts.first(where: { $0.id == hostID })
    else { return nil }
    return (connectorFactory(interactive), profile)
  }

  /// Whether a remote result still applies (its host was not edited or
  /// removed). This Mac's source always applies.
  private func stillConfigured(_ profile: HostProfile?) -> Bool {
    profile.map { model?.hosts.contains($0) ?? false } ?? true
  }

  /// Snoozes or reviews exactly this occurrence on the entry's own host,
  /// then rereads that host.
  func perform(_ request: AttentionRequest, on entry: Entry) {
    let hostID = entry.host.id
    guard let target = connector(for: hostID, interactive: true) else { return }
    let generation = self.generation
    Task {
      do throws(AttentionServiceError) {
        try await Self.send([request], to: entry.host, via: target.connector)
        guard !Task.isCancelled, stillConfigured(target.profile) else { return }
        refresh(hostIDs: [hostID])
      } catch {
        guard target.profile == nil || self.generation == generation,
          stillConfigured(target.profile)
        else { return }
        hostStates[hostID] = .failed(Self.describe(error))
      }
    }
  }

  /// Connects to `host` once and sends each request, returning how many
  /// were acknowledged before the first failure (which is thrown when
  /// none were).
  @discardableResult
  nonisolated private static func send(
    _ requests: [AttentionRequest],
    to host: NavigationHost,
    via connector: any AttentionServiceConnector
  ) async throws(AttentionServiceError) -> Int {
    let service = try await connector.connect(to: host)
    var sent = 0
    do throws(AttentionServiceError) {
      for request in requests {
        if let metadata = service as? any RoamingAttentionMetadataService {
          _ = try await metadata.metadata(request)
        } else if let inbox = service as? any AttentionInboxService {
          switch request {
          case let .snooze(reference, until):
            try await inbox.snooze(reference, until: until)
          case let .markReviewed(reference):
            try await inbox.markReviewed(reference)
          case let .markSeen(reference): try await inbox.markSeen(reference)
          case .workspaces, .inbox, .locate: break
          }
        } else {
          throw .unsupported("This host cannot serve inbox metadata.")
        }
        sent += 1
      }
    } catch {
      await service.close()
      if sent == 0 { throw error }
      return sent
    }
    await service.close()
    return sent
  }

  // MARK: Seen on display

  /// Showing an entry marks it seen; it never resolves it (spec.inbox.md
  /// §3.5). Each occurrence is sent once, batched per host over one
  /// connection that never prompts, without rereading the host: the
  /// entry is updated in place. A failure is not shown; a later display
  /// tries again.
  func shown(_ entry: Entry) {
    guard !entry.item.seen, seenSent.insert(entry.id).inserted else { return }
    pendingSeen.append(entry)
    guard seenFlush == nil else { return }
    seenFlush = Task { [weak self] in
      try? await Task.sleep(for: Self.seenDelay)
      self?.flushSeen()
    }
  }

  private func flushSeen() {
    seenFlush = nil
    let batches = Dictionary(grouping: pendingSeen, by: \.host.id)
    pendingSeen = []
    for (hostID, batch) in batches {
      guard let target = connector(for: hostID, interactive: false) else {
        seenSent.subtract(batch.map(\.id))
        continue
      }
      let requests = batch.map {
        AttentionRequest.markSeen(
          AttentionReference(source: $0.item.source, occurrence: $0.item.occurrence)
        )
      }
      Task {
        let sent = (try? await Self.send(
          requests,
          to: batch[0].host,
          via: target.connector
        )) ?? 0
        seenSent.subtract(batch.dropFirst(sent).map(\.id))
        guard stillConfigured(target.profile) else { return }
        markSeenLocally(Set(batch.prefix(sent).map(\.id)))
      }
    }
  }

  private func markSeenLocally(_ ids: Set<String>) {
    guard !ids.isEmpty else { return }
    func seen(_ entries: [Entry]) -> [Entry] {
      entries.map { entry in
        guard ids.contains(entry.id), !entry.item.seen else { return entry }
        var item = entry.item
        item.seen = true
        return Entry(host: entry.host, item: item)
      }
    }
    if localEntries.contains(where: { ids.contains($0.id) }) {
      localEntries = seen(localEntries)
    }
    if remoteEntries.contains(where: { ids.contains($0.id) }) {
      remoteEntries = seen(remoteEntries)
    }
  }

  // MARK: Local source

  /// Rereads the local source's needs-you and results sections. A newer
  /// read supersedes this one; a failure drops the entries it listed and
  /// keeps the reason.
  @discardableResult
  public func refreshLocal() -> Task<Void, Never>? {
    guard let local else { return nil }
    localRefresh?.cancel()
    let generation = UUID()
    localGeneration = generation
    if hostStates[local.host.id] == nil {
      hostStates[local.host.id] = .loading
    }
    let task = Task { [weak self] in
      let result: Result<(entries: [Entry], counts: InboxCounts), AttentionServiceError>
      do throws(AttentionServiceError) {
        let service = try await local.connector.connect(to: local.host)
        do throws(AttentionServiceError) {
          result = .success(
            try await Self.readInbox(service, host: local.host, isLocal: true)
          )
        } catch {
          await service.close()
          throw error
        }
        await service.close()
      } catch { result = .failure(error) }
      guard let self, self.localGeneration == generation, !Task.isCancelled
      else { return }
      switch result {
      case let .success(read):
        self.localEntries = read.entries
        self.hostStates[local.host.id] = .loaded(read.counts)
      case let .failure(error):
        self.localEntries = []
        self.hostStates[local.host.id] = .failed(Self.describe(error))
      }
      self.refreshedAt = .now
      self.localRefresh = nil
    }
    localRefresh = task
    return task
  }

  nonisolated static func describe(_ error: AttentionServiceError) -> String {
    switch error {
    case let .offline(reason), let .unsupported(reason), let .other(reason):
      reason
    case .unauthorized: "Sign-in to the Mac failed."
    case .notFound: "The item is no longer available."
    case .serviceRestarted: "SwiftMux restarted on the Mac."
    case .leaseHeld: "Another device controls this workspace."
    case .leaseChanged: "The workspace's controller changed."
    case .paneExited: "The pane exited."
    }
  }
}
