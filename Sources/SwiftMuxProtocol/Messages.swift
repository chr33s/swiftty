import Foundation

/// SMX/2: tagged Codable records carried as bounded XPC data payloads.
/// A change a running service of the previous version cannot decode bumps
/// the version, so a stale worker is reported as a different version rather
/// than failing to decode; additive requests use `ServiceFeatures`.
public enum SMX {
  public static let protocolVersion = 2
  /// Read-only viewers per workspace. Not configurable.
  public static let maxObservers = 4
  /// Versions this build can talk to. Only exact matches for now.
  public static let compatibleVersions: ClosedRange<Int> = 2 ... 2
  public static let build = "swiftmux-0.2"
  /// The one supported outer host profile for the terminal frontend.
  public static let terminalProfile = "swiftty-xterm-256color/1"
  /// The `TERM` installed for programs inside panes.
  public static let innerTerm = "swmux-256color"
  public static let fallbackInnerTerm = "xterm-256color"
  /// The installed durable gateway's native control service
  /// (docs/specs/durability.md §9); `swiftty` and `swmux` connect here.
  public static let gatewayControlService =
    "com.chr33s.swiftty.swiftmux-gateway.control"
}

// MARK: Errors

public struct MuxError: Error, Codable, Sendable, Equatable,
  CustomStringConvertible, LocalizedError
{
  public enum Code: String, Codable, Sendable {
    case alreadyAttached, notAttached, staleAttachment, staleGeometry
    case staleLayout, paneExited, historyUnavailable, resourceLimit
    case incompatibleVersion, notFound, invalidRequest, unauthorized
    case launchFailed, quiescing, serverInstanceChanged, connectionLost
    /// Another attachment holds the workspace lease; take over explicitly.
    case leaseHeld
    /// A mutation named an expected revision or generation that moved on.
    case staleRevision
    /// Input skipped a sequence number; resend from `nextExpected`.
    case inputGap
    /// A selected screen row changed since the client saw it.
    case selectionChanged
  }

  public var code: Code
  public var message: String

  public init(_ code: Code, _ message: String = "") {
    self.code = code
    self.message = message
  }

  public var description: String {
    message.isEmpty ? code.rawValue : "\(code.rawValue): \(message)"
  }

  /// Alerts show the code and message rather than a bridged error number.
  public var errorDescription: String? { description }
}

// MARK: Handshake

public enum FrontendKind: String, Codable, Sendable {
  /// `swmux` inside Swiftty.
  case terminal
  /// Native Swiftty pane views.
  case native
  /// Status, registration and one-shot commands; never holds a lease.
  case control
}

/// What a client can consume beyond the original single-controller attach.
/// A hello that omits this set attaches only as the sole controller, is
/// never sent a `ready` event, and cannot set a viewport.
public struct ClientCapabilities: OptionSet, Codable, Sendable, Equatable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  /// The client installs owned frames and waits for `ready`.
  public static let attachReadiness = ClientCapabilities(rawValue: 1 << 0)
  /// The client may request `role: observer`.
  public static let observers = ClientCapabilities(rawValue: 1 << 1)
  /// The client scrolls a viewport without resizing the PTY.
  public static let viewerViewport = ClientCapabilities(rawValue: 1 << 2)
  /// The client answers `clipboardRead` and `clipboardWrite` events.
  /// Only frontends with a pasteboard ask for it (not in `supported`).
  public static let clipboardRequests = ClientCapabilities(rawValue: 1 << 3)
  /// The client decodes `SMXB/1` frame records (docs/specs/swiftmux.md §4).
  public static let binaryFrames = ClientCapabilities(rawValue: 1 << 4)
  /// The client applies frame deltas and sends `requestFullFrame`.
  public static let frameDeltas = ClientCapabilities(rawValue: 1 << 5)

  public static let inboxAcknowledgementTokens = ClientCapabilities(
    rawValue: 1 << 6
  )
  /// The client takes `MuxEvent.program`: the program each pane runs, for
  /// its icon (not in `supported`; only frontends that show it ask).
  public static let paneProgram = ClientCapabilities(rawValue: 1 << 7)
  /// The client draws kitty graphics: frames carry `images` and the
  /// client fetches pixels with `imageChunk` (not in `supported`; only
  /// frontends that render images ask, docs/specs/graphics.md §14.1).
  public static let images = ClientCapabilities(rawValue: 1 << 8)
  /// The client decodes floating layers and a tab whose tiled tree is
  /// empty. Without it, attaching to a workspace that has a layer is
  /// refused.
  public static let floatingLayers = ClientCapabilities(rawValue: 1 << 9)
  /// `semantics` events: shell-integration marks for guest hosts
  /// (docs/specs/swiftmux.md §14.5).
  public static let semanticMarks = ClientCapabilities(rawValue: 1 << 10)

  public static let supported: ClientCapabilities = [
    .attachReadiness, .observers, .viewerViewport, .binaryFrames, .frameDeltas,
    .inboxAcknowledgementTokens, .floatingLayers,
  ]
}

/// Writer or read-only viewer.
public enum AttachmentRole: String, Codable, Sendable, Equatable {
  case controller
  case observer
}

public struct Hello: Codable, Sendable {
  public var protocolVersion: Int
  public var build: String
  public var frontend: FrontendKind
  public var terminalProfile: String?
  /// Empty when the peer omitted the field (single controller only).
  public var capabilities: ClientCapabilities
  /// Accepted only from the currently authenticated gateway by a scoped worker.
  public var forwardedTransport: LeaseHolder.Transport?

  public init(
    frontend: FrontendKind,
    terminalProfile: String? = nil,
    protocolVersion: Int = SMX.protocolVersion,
    build: String = SMX.build,
    capabilities: ClientCapabilities = .supported,
    forwardedTransport: LeaseHolder.Transport? = nil
  ) {
    self.protocolVersion = protocolVersion
    self.build = build
    self.frontend = frontend
    self.terminalProfile = terminalProfile
    self.capabilities = capabilities
    self.forwardedTransport = forwardedTransport
  }

  private enum CodingKeys: String, CodingKey {
    case protocolVersion, build, frontend, terminalProfile, capabilities
    case forwardedTransport
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
    build = try container.decode(String.self, forKey: .build)
    frontend = try container.decode(FrontendKind.self, forKey: .frontend)
    terminalProfile = try container.decodeIfPresent(
      String.self,
      forKey: .terminalProfile
    )
    forwardedTransport = try container.decodeIfPresent(
      LeaseHolder.Transport.self,
      forKey: .forwardedTransport
    )
    capabilities =
      try container.decodeIfPresent(
        ClientCapabilities.self,
        forKey: .capabilities
      ) ?? []
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(protocolVersion, forKey: .protocolVersion)
    try container.encode(build, forKey: .build)
    try container.encode(frontend, forKey: .frontend)
    try container.encodeIfPresent(
      forwardedTransport,
      forKey: .forwardedTransport
    )
    try container.encodeIfPresent(terminalProfile, forKey: .terminalProfile)
    if !capabilities.isEmpty {
      try container.encode(capabilities, forKey: .capabilities)
    }
  }
}

/// Requests and input a service accepts beyond the original profile. A
/// frontend uses a feature only when the welcome lists it, so it can
/// still talk to a service started from an older build.
public struct ServiceFeatures: OptionSet, Codable, Sendable, Equatable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  /// `MuxInput.mouse` and the frame's mouse-reporting modes.
  public static let mouseReporting = ServiceFeatures(rawValue: 1 << 0)
  /// `ScrollRequest.oldest` and `.prompt`.
  public static let historyJumps = ServiceFeatures(rawValue: 1 << 1)
  /// `clearScreen` and `resetTerminal`.
  public static let terminalControl = ServiceFeatures(rawValue: 1 << 2)
  /// `link`, `commandOutput` and `MuxInput.moveCursor`.
  public static let shellIntegration = ServiceFeatures(rawValue: 1 << 3)
  /// `MuxKey.keypad`. Clients send the main-keyboard key without it.
  public static let keypadKeys = ServiceFeatures(rawValue: 1 << 4)
  /// Kitty clipboard events (to clients with `clipboardRequests`), their
  /// result commands, and `MuxInput.clipboardPaste`.
  public static let kittyClipboard = ServiceFeatures(rawValue: 1 << 5)
  /// `PaneFrame.dropTarget` and `MuxInput.drag`.
  public static let dropTargets = ServiceFeatures(rawValue: 1 << 6)

  public static let javaScript = ServiceFeatures(rawValue: 1 << 7)
  /// `SMXB/1` frames to clients with `ClientCapabilities.binaryFrames`.
  public static let binaryFrames = ServiceFeatures(rawValue: 1 << 8)
  /// Frame deltas to clients with `ClientCapabilities.frameDeltas`, and
  /// `ClientMessage.requestFullFrame`.
  public static let frameDeltas = ServiceFeatures(rawValue: 1 << 9)
  /// Row versions in frames and `MuxCommand.copySelection`.
  public static let liveSelection = ServiceFeatures(rawValue: 1 << 10)
  /// Authenticated gateway metadata subscription on a workspace-scoped worker.
  public static let workspaceGraph = ServiceFeatures(rawValue: 1 << 11)

  public static let inboxAcknowledgementTokens = ServiceFeatures(
    rawValue: 1 << 12
  )
  /// `savedLayoutState`, `newWorkspaceFromTemplate` and End dispositions
  /// on a workspace-scoped worker (docs/specs/durability.md §12.2).
  public static let savedLayoutMetadata = ServiceFeatures(rawValue: 1 << 13)
  /// `endWorkspaceIfUnused` and `roamingSessionChanged`, for a roaming
  /// host outside the service (a durable gateway).
  public static let roamingControl = ServiceFeatures(rawValue: 1 << 14)
  /// Kitty graphics in panes: `PaneFrame.images` and `imageChunk`
  /// (docs/specs/graphics.md §14).
  public static let kittyGraphics = ServiceFeatures(rawValue: 1 << 15)
  /// Floating layers: `floatPane`, `newLayer`, `placeLayer`, `orderLayer`,
  /// `minimizeLayer`, `closeLayer`, `dockPane` and `setLayerRatio`.
  public static let floatingLayers = ServiceFeatures(rawValue: 1 << 16)
  /// `automationAction`: a `js:NAME` key binding runs a registered
  /// `config.js` handler. Older workers only know `automationKey`.
  public static let javaScriptKeyActions = ServiceFeatures(rawValue: 1 << 17)
  /// `historyRows` (docs/specs/swiftmux.md §14.4).
  public static let historyRows = ServiceFeatures(rawValue: 1 << 18)
  /// `semantics` events to clients with `ClientCapabilities.semanticMarks`
  /// (§14.5).
  public static let semanticMarks = ServiceFeatures(rawValue: 1 << 19)

  public static let supported: ServiceFeatures = [
    .mouseReporting, .historyJumps, .terminalControl, .shellIntegration,
    .keypadKeys, .kittyClipboard, .dropTargets, .javaScript, .binaryFrames,
    .frameDeltas, .liveSelection, .inboxAcknowledgementTokens, .roamingControl,
    .kittyGraphics, .floatingLayers, .javaScriptKeyActions, .historyRows,
    .semanticMarks,
  ]
}

/// One shell command's marks (OSC 133 / OSC 633) as absolute rows of the
/// pane's history generation (docs/specs/swiftmux.md §14.5).
public struct CommandMarks: Codable, Sendable, Equatable {
  public static let maxCommandLineBytes = 4096
  /// A: the prompt starts on this row.
  public var promptRow: Int
  /// B: the command line starts here.
  public var inputRow: Int?
  public var inputColumn: Int?
  /// C: output starts on this row.
  public var outputRow: Int?
  /// The command line, as the shell reported it or as typed. Untrusted.
  public var commandLine: String?
  /// D: the command finished.
  public var finished: Bool
  public var exitCode: Int?

  public init(
    promptRow: Int,
    inputRow: Int? = nil,
    inputColumn: Int? = nil,
    outputRow: Int? = nil,
    commandLine: String? = nil,
    finished: Bool = false,
    exitCode: Int? = nil
  ) {
    self.promptRow = promptRow
    self.inputRow = inputRow
    self.inputColumn = inputColumn
    self.outputRow = outputRow
    self.commandLine = commandLine
    self.finished = finished
    self.exitCode = exitCode
  }
}

/// A pane's recent shell commands, working directory and whether its shell
/// reports command lines (OSC 633 ; E), sent when any changes.
public struct PaneSemantics: Codable, Sendable, Equatable {
  public static let maxCommands = 128
  public var pane: PaneID
  public var generation: UInt64
  /// Oldest first.
  public var commands: [CommandMarks]
  public var workingDirectory: String?
  public var richCommands: Bool

  public init(
    pane: PaneID,
    generation: UInt64,
    commands: [CommandMarks],
    workingDirectory: String?,
    richCommands: Bool
  ) {
    self.pane = pane
    self.generation = generation
    self.commands = commands
    self.workingDirectory = workingDirectory
    self.richCommands = richCommands
  }
}

/// Main-screen rows of one pane by absolute address
/// (docs/specs/swiftmux.md §14.4), for guest hosts that keep their own
/// scrollback. Moves no viewport.
public struct HistoryRows: Codable, Sendable, Equatable {
  /// Rows per request.
  public static let maxRows = 256
  public var generation: UInt64
  /// Absolute row of `output`'s first row (after clamping to what exists).
  public var first: Int
  /// `SavedOutput` encoding of the rows.
  public var output: Data

  public init(generation: UInt64, first: Int, output: Data) {
    self.generation = generation
    self.first = first
    self.output = output
  }
}

public struct Welcome: Codable, Sendable {
  public var protocolVersion: Int
  public var build: String
  public var server: ServerInstanceID
  public var acceptedProfile: String?
  public var limits: MuxLimits
  public var innerTerm: String
  /// Empty when the service omitted the field (an older build).
  public var features: ServiceFeatures
  /// Echoes the accepted gateway declaration; absence means no forwarding
  /// support.
  public var forwardedTransport: LeaseHolder.Transport?

  public init(
    protocolVersion: Int,
    build: String,
    server: ServerInstanceID,
    acceptedProfile: String?,
    limits: MuxLimits,
    innerTerm: String,
    features: ServiceFeatures = [],
    forwardedTransport: LeaseHolder.Transport? = nil
  ) {
    self.protocolVersion = protocolVersion
    self.build = build
    self.server = server
    self.acceptedProfile = acceptedProfile
    self.limits = limits
    self.innerTerm = innerTerm
    self.features = features
    self.forwardedTransport = forwardedTransport
  }

  private enum CodingKeys: String, CodingKey {
    case protocolVersion, build, server, acceptedProfile, limits, innerTerm
    case features, forwardedTransport
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
    build = try container.decode(String.self, forKey: .build)
    server = try container.decode(ServerInstanceID.self, forKey: .server)
    acceptedProfile = try container.decodeIfPresent(
      String.self,
      forKey: .acceptedProfile
    )
    limits = try container.decode(MuxLimits.self, forKey: .limits)
    innerTerm = try container.decode(String.self, forKey: .innerTerm)
    forwardedTransport = try container.decodeIfPresent(
      LeaseHolder.Transport.self,
      forKey: .forwardedTransport
    )
    features =
      try container.decodeIfPresent(ServiceFeatures.self, forKey: .features)
      ?? []
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(protocolVersion, forKey: .protocolVersion)
    try container.encode(build, forKey: .build)
    try container.encode(server, forKey: .server)
    try container.encodeIfPresent(acceptedProfile, forKey: .acceptedProfile)
    try container.encode(limits, forKey: .limits)
    try container.encode(innerTerm, forKey: .innerTerm)
    try container.encodeIfPresent(
      forwardedTransport,
      forKey: .forwardedTransport
    )
    if !features.isEmpty { try container.encode(features, forKey: .features) }
  }
}

// MARK: Workspace model snapshots

public struct PaneSummary: Codable, Sendable, Equatable {
  public var id: PaneID
  public var columns: Int
  public var rows: Int
  public var title: String
  public var pid: Int32?
  /// Set once the pane's process exited and output drained.
  public var exitStatus: Int32?
  public var workingDirectory: String?
  /// The program the pane runs in its foreground, as `MuxEvent.program`
  /// reports it; nil when unknown (or from an older service).
  public var program: String?

  public init(
    id: PaneID,
    columns: Int,
    rows: Int,
    title: String = "",
    pid: Int32? = nil,
    exitStatus: Int32? = nil,
    workingDirectory: String? = nil,
    program: String? = nil
  ) {
    self.id = id
    self.columns = columns
    self.rows = rows
    self.title = title
    self.pid = pid
    self.exitStatus = exitStatus
    self.workingDirectory = workingDirectory
    self.program = program
  }
}

/// An array decoded as empty when its key is missing and left out of the
/// encoding when empty, so a peer that predates the field still decodes.
@propertyWrapper
public struct OmittedWhenEmpty<Element: Codable & Sendable & Equatable>:
  Codable, Sendable, Equatable
{
  public var wrappedValue: [Element]

  public init(wrappedValue: [Element]) { self.wrappedValue = wrappedValue }

  public init(from decoder: any Decoder) throws {
    wrappedValue = try decoder.singleValueContainer().decode([Element].self)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(wrappedValue)
  }
}

extension KeyedDecodingContainer {
  public func decode<Element>(
    _: OmittedWhenEmpty<Element>.Type,
    forKey key: Key
  ) throws -> OmittedWhenEmpty<Element> {
    OmittedWhenEmpty(
      wrappedValue: try decodeIfPresent([Element].self, forKey: key) ?? []
    )
  }
}

extension KeyedEncodingContainer {
  public mutating func encode<Element>(
    _ value: OmittedWhenEmpty<Element>,
    forKey key: Key
  ) throws {
    guard !value.wrappedValue.isEmpty else { return }
    try encode(value.wrappedValue, forKey: key)
  }
}

public struct TabSnapshot: Codable, Sendable, Equatable {
  public var id: TabID
  public var name: String
  /// The tiled tree. Nil once every tiled pane has been floated; the tab
  /// stays open while a layer remains.
  public var layout: LayoutNode?
  /// Back to front. Empty for a tab that has never floated a pane, and
  /// omitted on the wire then so an older snapshot still decodes.
  @OmittedWhenEmpty
  public var layers: [FloatingLayer] = []
  public var activePane: PaneID
  /// Displayed alone while set; the split tree and layers are retained.
  public var zoomedPane: PaneID?

  public init(
    id: TabID,
    name: String,
    layout: LayoutNode?,
    activePane: PaneID,
    zoomedPane: PaneID? = nil,
    layers: [FloatingLayer] = []
  ) {
    self.id = id
    self.name = name
    self.layout = layout
    self.layers = layers
    self.activePane = activePane
    self.zoomedPane = zoomedPane
  }
}

public struct WorkspaceSnapshot: Codable, Sendable, Equatable {
  public var id: WorkspaceID
  public var name: String
  public var tabs: [TabSnapshot]
  public var activeTab: TabID
  public var panes: [PaneSummary]
  /// Increments on every committed layout mutation.
  public var layoutRevision: UInt64
  /// Set on an attach or takeover reply. Layout events leave it nil.
  public var attachmentRole: AttachmentRole?

  public var activeTabSnapshot: TabSnapshot? {
    tabs.first { $0.id == activeTab }
  }

  public func pane(_ id: PaneID) -> PaneSummary? { panes.first { $0.id == id } }

  public func tab(containing pane: PaneID) -> TabSnapshot? {
    tabs.first { $0.contains(pane) }
  }

  public init(
    id: WorkspaceID,
    name: String,
    tabs: [TabSnapshot],
    activeTab: TabID,
    panes: [PaneSummary],
    layoutRevision: UInt64,
    attachmentRole: AttachmentRole? = nil
  ) {
    self.id = id
    self.name = name
    self.tabs = tabs
    self.activeTab = activeTab
    self.panes = panes
    self.layoutRevision = layoutRevision
    self.attachmentRole = attachmentRole
  }
}

/// Where a workspace was opened from (docs/specs/swiftmux.md §14.2): a guest
/// host such as VS Code or Zed, its project directory and an optional client
/// key. A selection label for `swmux open`, never authority.
public struct WorkspaceOrigin: Codable, Sendable, Hashable {
  public static let maxHostBytes = 64
  public static let maxProjectBytes = 1024
  public static let maxKeyBytes = 256
  /// The origin key of workspaces started for agent terminals; `open`
  /// never resumes one.
  public static let agentKey = "agent"

  /// VS Code's agent tools mark the hidden terminals they start
  /// (`COPILOT_AGENT=1`, `AI_AGENT=github_copilot_…`). Other tools export
  /// `AI_AGENT` to everything they run, and an editor started from one
  /// would inherit it, so only VS Code's own value counts.
  public static func isAgentTerminal(_ env: [String: String]) -> Bool {
    !(env["COPILOT_AGENT"] ?? "").isEmpty
      || (env["AI_AGENT"] ?? "").hasPrefix("github_copilot")
  }

  public var host: String
  public var project: String
  public var key: String?

  public init(host: String, project: String, key: String? = nil) {
    self.host = host
    self.project = project
    self.key = key
  }

  /// Nonempty, bounded and free of control characters.
  public var isValid: Bool {
    func ok(_ text: String, _ limit: Int) -> Bool {
      !text.isEmpty && text.utf8.count <= limit
        && !text.unicodeScalars.contains {
          $0.value < 0x20 || (0x7F ... 0x9F).contains($0.value)
        }
    }
    return ok(host, Self.maxHostBytes) && ok(project, Self.maxProjectBytes)
      && project.hasPrefix("/") && key.map { ok($0, Self.maxKeyBytes) } ?? true
  }
}

public struct WorkspaceSummary: Codable, Sendable, Hashable {
  public var id: WorkspaceID
  public var name: String
  public var tabCount: Int
  public var paneCount: Int
  public var createdAt: Date
  public var isAttached: Bool
  /// Generation of the current (or last) lease; `takeover` names it.
  public var leaseGeneration: UInt64
  /// Who holds the lease, for takeover prompts.
  public var leaseHolder: LeaseHolder?
  /// Panes whose process has not exited (nil from older services).
  public var livePaneCount: Int?
  /// Where the workspace was opened from (nil for none, or older services).
  public var origin: WorkspaceOrigin?
  /// Number of observer attachments (nil from older services).
  public var observerCount: Int?

  public init(
    id: WorkspaceID,
    name: String,
    tabCount: Int,
    paneCount: Int,
    createdAt: Date,
    isAttached: Bool,
    leaseGeneration: UInt64 = 0,
    leaseHolder: LeaseHolder? = nil,
    livePaneCount: Int? = nil,
    origin: WorkspaceOrigin? = nil,
    observerCount: Int? = nil
  ) {
    self.origin = origin
    self.observerCount = observerCount
    self.id = id
    self.name = name
    self.tabCount = tabCount
    self.paneCount = paneCount
    self.createdAt = createdAt
    self.isAttached = isAttached
    self.leaseGeneration = leaseGeneration
    self.leaseHolder = leaseHolder
    self.livePaneCount = livePaneCount
  }
}

public struct LeaseHolder: Codable, Sendable, Hashable {
  public enum Transport: String, Codable, Sendable { case local, remote }
  public var transport: Transport
  public var frontend: FrontendKind
  public var since: Date
  /// When the holder last wrote input (nil before any, or from older
  /// services): an idle holder may be taken over without asking.
  public var lastInput: Date?

  public init(
    transport: Transport,
    frontend: FrontendKind,
    since: Date,
    lastInput: Date? = nil
  ) {
    self.transport = transport
    self.frontend = frontend
    self.since = since
    self.lastInput = lastInput
  }
}

public struct ServiceStatus: Codable, Sendable, Equatable {
  public var server: ServerInstanceID
  public var build: String
  public var pid: Int32
  public var startedAt: Date
  public var workspaces: Int
  /// Includes admitted launches and panes retained through teardown, so
  /// zero is meaningful at the ordered update barrier.
  public var panes: Int
  public var attached: Bool
  public var quiescing: Bool
  public var innerTerm: String

  public init(
    server: ServerInstanceID,
    build: String,
    pid: Int32,
    startedAt: Date,
    workspaces: Int,
    panes: Int,
    attached: Bool,
    quiescing: Bool,
    innerTerm: String
  ) {
    self.server = server
    self.build = build
    self.pid = pid
    self.startedAt = startedAt
    self.workspaces = workspaces
    self.panes = panes
    self.attached = attached
    self.quiescing = quiescing
    self.innerTerm = innerTerm
  }
}

// MARK: Commands

/// Attach payload: always `{selector, role}` on the wire.
public struct AttachRequest: Codable, Sendable, Equatable {
  public var selector: WorkspaceSelector
  public var role: AttachmentRole

  public init(_ selector: WorkspaceSelector, role: AttachmentRole = .controller)
  {
    self.selector = selector
    self.role = role
  }
}

/// One viewer's window onto a pane. Display size crops or pads the
/// authoritative grid; it does not change the PTY.
public struct ViewportRequest: Codable, Sendable, Equatable {
  public var pane: PaneID
  /// Absolute row pinned at the top of the viewport. Ignored when
  /// `followTail` is set.
  public var anchorRow: Int?
  public var followTail: Bool
  public var historyGeneration: UInt64
  /// Nil uses the authoritative grid size.
  public var rows: Int?
  public var columns: Int?

  public init(
    pane: PaneID,
    anchorRow: Int? = nil,
    followTail: Bool,
    historyGeneration: UInt64,
    rows: Int? = nil,
    columns: Int? = nil
  ) {
    self.pane = pane
    self.anchorRow = anchorRow
    self.followTail = followTail
    self.historyGeneration = historyGeneration
    self.rows = rows
    self.columns = columns
  }
}

/// Sent once the attachment has installed a current frame for every
/// required visible pane. Hidden panes are absent from `initialFrames`.
public struct ReadyNotice: Codable, Sendable, Equatable {
  public struct PaneRevision: Codable, Sendable, Equatable {
    public var pane: PaneID
    public var frameRevision: UInt64
    public var geometryRevision: UInt64

    public init(pane: PaneID, frameRevision: UInt64, geometryRevision: UInt64) {
      self.pane = pane
      self.frameRevision = frameRevision
      self.geometryRevision = geometryRevision
    }
  }

  public var attachment: AttachmentID
  public var server: ServerInstanceID
  public var initialFrames: [PaneRevision]

  public init(
    attachment: AttachmentID,
    server: ServerInstanceID,
    initialFrames: [PaneRevision]
  ) {
    self.attachment = attachment
    self.server = server
    self.initialFrames = initialFrames
  }
}

public enum WorkspaceSelector: Codable, Sendable, Equatable {
  case id(WorkspaceID)
  case name(String)
  /// The most recently created workspace.
  case latest
}

public struct LaunchSpec: Codable, Sendable, Equatable {
  /// Program and arguments; nil starts the user's login shell.
  public var command: [String]?
  public var workingDirectory: String?
  /// Environment snapshot, taken by the creating frontend.
  public var environment: [String: String]
  /// Fresh `OSC7577_TOKEN` for this pane. Nil is omitted on the wire so
  /// an older guardian still decodes the spawn. The launcher strips any
  /// token already in `environment`.
  public var resumeToken: String?

  public init(
    command: [String]? = nil,
    workingDirectory: String? = nil,
    environment: [String: String] = [:],
    resumeToken: String? = nil
  ) {
    self.command = command
    self.workingDirectory = workingDirectory
    self.environment = environment
    self.resumeToken = resumeToken
  }
}

public struct NewWorkspaceRequest: Codable, Sendable, Equatable {
  public var name: String?
  public var columns: Int
  public var rows: Int
  public var launch: LaunchSpec
  /// Keep a pane's final screen after its process exits.
  public var remainOnExit: Bool
  /// `launch` before the frontend applied `terminal.preferred_shell`: what
  /// new tabs reuse when no shell is preferred, so clearing the preference
  /// never revives the shell the first pane started with. Nil (older
  /// frontends, other clients) reuses `launch`.
  public var baseLaunch: LaunchSpec?
  /// The settings file the frontend reads and edits; the service reads
  /// `terminal.preferred_shell` from it for new tabs and splits. Nil uses
  /// the service's own discovery.
  public var configPath: String?
  /// Where the workspace is opened from (docs/specs/swiftmux.md §14.2).
  public var origin: WorkspaceOrigin?
  /// End the workspace when its last attachment detaches (agent terminals,
  /// §14.5). Nil or false keeps it, as every other workspace.
  public var endWhenDetached: Bool?
  /// End the workspace once nothing has been attached to it for this many
  /// seconds (`multiplexer.guest_detached_ttl_hours`, §14.3). Nil never.
  public var detachedTimeout: Double?

  public init(
    name: String? = nil,
    columns: Int = 80,
    rows: Int = 24,
    launch: LaunchSpec = LaunchSpec(),
    remainOnExit: Bool = false,
    baseLaunch: LaunchSpec? = nil,
    configPath: String? = nil,
    origin: WorkspaceOrigin? = nil,
    endWhenDetached: Bool? = nil,
    detachedTimeout: Double? = nil
  ) {
    self.origin = origin
    self.endWhenDetached = endWhenDetached
    self.detachedTimeout = detachedTimeout
    self.name = name
    self.columns = columns
    self.rows = rows
    self.launch = launch
    self.remainOnExit = remainOnExit
    self.baseLaunch = baseLaunch
    self.configPath = configPath
  }
}

/// Cell dimensions for visible panes, computed by the frontend after
/// subtracting its own decoration.
public struct GeometryBatch: Codable, Sendable, Equatable {
  public struct Entry: Codable, Sendable, Equatable {
    public var pane: PaneID
    public var columns: Int
    public var rows: Int
    /// The frontend's cell size in device pixels, for pixel-size reports
    /// and kitty graphics sizing; nil from older clients.
    public var cellWidth: Int?
    public var cellHeight: Int?
    public init(
      pane: PaneID,
      columns: Int,
      rows: Int,
      cellWidth: Int? = nil,
      cellHeight: Int? = nil
    ) {
      self.pane = pane
      self.columns = columns
      self.rows = rows
      self.cellWidth = cellWidth
      self.cellHeight = cellHeight
    }
  }

  public var layoutRevision: UInt64
  /// Frontend-chosen, increasing; frames echo the accepted generation.
  public var generation: UInt64
  public var entries: [Entry]

  public init(layoutRevision: UInt64, generation: UInt64, entries: [Entry]) {
    self.layoutRevision = layoutRevision
    self.generation = generation
    self.entries = entries
  }
}

/// Stable history address: absolute row valid for one addressing
/// generation of one screen.
public struct HistoryAddress: Codable, Sendable, Hashable {
  public var generation: UInt64
  public var alternateScreen: Bool
  public var row: Int

  public init(generation: UInt64, alternateScreen: Bool, row: Int) {
    self.generation = generation
    self.alternateScreen = alternateScreen
    self.row = row
  }
}

public enum ScrollRequest: Codable, Sendable, Equatable {
  /// Positive scrolls toward older history.
  case lines(Int)
  case pages(Int)
  case bottom
  /// Show `address` as the top viewport row.
  case top(HistoryAddress)
  /// The oldest retained row at the top (`historyJumps`).
  case oldest
  /// The `n`th shell prompt above (negative) or below (positive) the top
  /// row becomes the top row (`historyJumps`). Fails with `notFound` when
  /// there is no such prompt.
  case prompt(Int)
}

public enum MuxCommand: Codable, Sendable, Equatable {
  // Control (no lease required).
  case status
  case listWorkspaces
  case newWorkspace(NewWorkspaceRequest)
  /// A reopened saved layout with fresh processes (`savedLayoutMetadata`).
  /// Replies `createdFromTemplate`.
  case newWorkspaceFromTemplate(WorkspaceTemplate)
  /// Nil disposition is `ended`. Only the issuer knows why it ends.
  case endWorkspace(
    WorkspaceSelector,
    disposition: SavedLayoutDisposition? = nil
  )
  case renameWorkspace(WorkspaceSelector, name: String)
  /// Ends a workspace a roaming host created, but only while it is still
  /// unused: every pane exited (`onlyIfExited`), or no local frontend ever
  /// attached. Checked in service order; `notFound` when it was kept.
  /// Local control clients only (`roamingControl`).
  case endWorkspaceIfUnused(WorkspaceID, onlyIfExited: Bool)
  /// A device's roaming session changed state, for automation scripts.
  /// Local control clients only (`roamingControl`).
  case roamingSessionChanged(id: String, workspace: WorkspaceID, state: String)
  /// Releases the current interactive lease, whoever holds it.
  case detachActive
  /// Quiesce, then end every workspace and report the empty barrier.
  case endAllWorkspaces
  /// Stops (or resumes) admitting new workspaces and panes, for updates.
  /// An update freeze belongs to the connection that began it. Only that
  /// owner may repeat or release it; losing the owner restores admission
  /// unless the service has begun terminal shutdown.
  case quiesce(Bool)
  /// Default colours and light/dark scheme reported by every pane's
  /// engine (OSC 10/11/4 queries, mode 2031); also used for new panes.
  case setTheme(MuxTheme)

  // Attachment.
  case attach(AttachRequest)
  /// Fences the current holder of the workspace's lease and attaches.
  /// `expectedLease` must name the lease generation the user saw, so a
  /// stale prompt cannot displace a newer holder.
  case takeover(WorkspaceSelector, expectedLease: UInt64)
  /// Gateway relay only (docs/specs/durability.md §6): after a planned
  /// replacement, continue the controller lease the checkpoint carried.
  /// `nextInput` is the relay's watermark: every sequence after the
  /// checkpoint's was refused by the frozen worker, so it is never reused.
  case resumeAttachment(AttachmentID, nextInput: UInt64)
  case detach
  case switchWorkspace(WorkspaceSelector)

  // Metadata observation (no lease, never resizes panes).
  /// Workspace list and lease changes as `workspaces` events.
  case observeWorkspaces(Bool)
  /// Internal gateway discovery; never acquires an attachment or writer lease.
  /// True returns the current graph and rearms one graph-event credit.
  case observeWorkspaceGraph(Bool)
  /// Internal gateway saving (`savedLayoutMetadata`): the graph with pane
  /// launches, local directories and the causes since the last read.
  case savedLayoutState
  /// Internal gateway saving (C1): one page of a pane's newest main-screen
  /// rows. Offset 0 takes a new snapshot unless unchanged since the
  /// revision; later offsets read that snapshot. Replies `savedOutputPage`.
  case exportSavedOutput(pane: PaneID, ifChangedSince: UInt64?, offset: Int)
  case subscribeInbox(Bool)
  /// Local native automation UI; events only follow an explicit subscription.
  case subscribeAutomation(Bool)
  /// Runs the `config.js` handler a `js:name` key binding names, with
  /// `currentPane` bound to `pane`.
  case automationAction(pane: PaneID, name: String)
  case automationFocus(PaneID)
  case inbox(InboxQuery)
  case locateAttention(AttentionReference)
  /// Marks exactly this occurrence seen; never resolves it.
  case markSeen(AttentionReference)
  /// Nil `until` clears the snooze.
  case snooze(AttentionReference, until: Date?)
  /// Dismisses a failure or result (`reviewed`); a request stays until
  /// the program resolves it.
  case markReviewed(AttentionReference)

  // Layout (lease required).
  case newTab(name: String?, launch: LaunchSpec?)
  case selectTab(TabID)
  case renameTab(TabID, name: String)
  case endTab(TabID)
  case split(pane: PaneID, axis: SplitAxis, launch: LaunchSpec?)
  case focusPane(PaneID)
  case toggleZoom(TabID)
  case setSplitRatio(tab: TabID, path: [Bool], ratio: Double)
  /// Lifts a tiled pane into a new front layer. Clears zoom.
  case floatPane(pane: PaneID, bounds: LayerRect)
  /// A new pane in a new front layer of `tab`.
  case newLayer(tab: TabID, bounds: LayerRect, launch: LaunchSpec?)
  /// Moves or resizes a floating layer. The rectangle must fit in the tab.
  case placeLayer(layer: LayerID, bounds: LayerRect)
  /// `before == nil` brings `layer` to the front. Otherwise it sits just
  /// below `before`.
  case orderLayer(layer: LayerID, before: LayerID?)
  /// A minimized layer keeps running and is not drawn. Refused when it
  /// would hide the tab's last visible pane.
  case minimizeLayer(layer: LayerID, minimized: Bool)
  /// Ends every pane in the layer. The tab closes when nothing remains.
  case closeLayer(LayerID)
  /// Puts a floated pane back into the tiled tree. `beside` is the tiled
  /// pane it splits. Nil docks beside the first tiled pane, or becomes
  /// the whole tree when the tile is empty.
  case dockPane(pane: PaneID, beside: PaneID?, axis: SplitAxis)
  /// The split ratio inside a floating layer.
  case setLayerRatio(layer: LayerID, path: [Bool], ratio: Double)
  /// Workspace › Don't Save Output (`savedLayoutMetadata`).
  case setOutputOptOut(Bool)
  case endPane(PaneID)
  case setGeometry(GeometryBatch)
  /// Visible panes whose frames this attachment wants.
  case setSubscriptions([PaneID])
  /// Moves this attachment's viewport. Does not resize the PTY.
  /// Observers may call it; it never changes another viewer's anchor.
  case setViewport(ViewportRequest)
  /// Main-screen rows `first ..< first + count` (at most
  /// `HistoryRows.maxRows`) of `generation`, clamped to what is retained.
  /// A stale generation fails `historyUnavailable`.
  case historyRows(pane: PaneID, generation: UInt64, first: Int, count: Int)

  // History: each attachment's viewport. Observers may scroll and search.
  case scroll(pane: PaneID, ScrollRequest)
  case search(pane: PaneID, query: String)
  case searchStep(pane: PaneID, forward: Bool)
  case endSearch(pane: PaneID)

  // Terminal control (lease required; `terminalControl`).
  /// Clears the screen, keeping the cursor's line at the top.
  case clearScreen(PaneID)
  /// Full terminal reset (RIS) of the pane's emulator; the process stays.
  case resetTerminal(PaneID)

  // Shell integration (`shellIntegration`); read-only.
  /// The link at a cell: an OSC 8 hyperlink, or with `detectURLs` a URL in
  /// the text. Replies `link`.
  case link(pane: PaneID, at: HistoryAddress, column: Int, detectURLs: Bool)
  /// The output of the command around `at` (nil: the most recent with
  /// output), from OSC 133 marks. Scrolls it into view; replies
  /// `commandOutput`.
  case commandOutput(pane: PaneID, at: HistoryAddress?)
  /// With `liveSelection`: the text of a selection, from the authoritative
  /// grid (docs/specs/swiftmux.md §4, "Live selection across pages").
  case copySelection(CopySelectionRequest)

  /// With `kittyGraphics`: pixels of an image a frame references, from
  /// byte `offset`. Replies `imageChunk`, or `notFound` once the image
  /// has been replaced or deleted.
  case imageChunk(pane: PaneID, key: UInt64, offset: Int)

  // Kitty clipboard (lease required; `kittyClipboard`).
  case clipboardReadResult(pane: PaneID, token: UInt64, MuxClipboardReadResult)
  case clipboardWriteResult(
    pane: PaneID,
    token: UInt64,
    MuxClipboardWriteResult
  )

  /// Admitted at the update barrier: status, leaving, ending sessions
  /// and toggling quiescence. Everything that changes the workspace
  /// graph or starts work is refused.
  public var allowedWhileQuiescing: Bool {
    switch self {
    case .status, .listWorkspaces, .detachActive, .detach, .endWorkspace,
      .endAllWorkspaces, .quiesce, .endPane, .endTab, .setGeometry,
      .setSubscriptions, .setViewport, .scroll, .searchStep, .endSearch,
      .clearScreen, .resetTerminal, .link, .commandOutput, .setTheme,
      .observeWorkspaces, .observeWorkspaceGraph, .savedLayoutState,
      .exportSavedOutput, .subscribeAutomation, .subscribeInbox, .inbox,
      .locateAttention, .markSeen, .snooze, .markReviewed, .clipboardReadResult,
      .clipboardWriteResult, .copySelection, .closeLayer:
      true
    default: false
    }
  }

  /// Admitted while a planned replacement is frozen: reads that change no
  /// engine or graph state (docs/specs/durability.md §7.2).
  public var allowedWhileMigrating: Bool {
    switch self {
    case .status, .listWorkspaces, .observeWorkspaces, .observeWorkspaceGraph,
      .savedLayoutState, .exportSavedOutput, .inbox, .detach:
      true
    default: false
    }
  }

  /// Read-only viewer commands. Everything else is refused to an observer.
  public var allowedForObserver: Bool {
    switch self {
    case .status, .listWorkspaces, .detach, .observeWorkspaces,
      .observeWorkspaceGraph, .subscribeAutomation, .subscribeInbox, .inbox,
      .locateAttention, .setSubscriptions, .setViewport, .scroll, .search,
      .searchStep, .endSearch, .copySelection, .imageChunk:
      true
    default: false
    }
  }

  public var requiresLease: Bool {
    switch self {
    case .status, .listWorkspaces, .newWorkspace, .endWorkspace,
      .renameWorkspace, .detachActive, .endAllWorkspaces, .quiesce, .attach,
      .setTheme, .takeover, .observeWorkspaces, .observeWorkspaceGraph,
      .savedLayoutState, .exportSavedOutput, .newWorkspaceFromTemplate,
      .subscribeAutomation, .subscribeInbox, .inbox, .locateAttention,
      .markSeen, .snooze, .markReviewed, .resumeAttachment,
      .endWorkspaceIfUnused, .roamingSessionChanged:
      false
    default: true
    }
  }
}

/// One end of a selection: a cell at an absolute history address.
public struct SelectionPoint: Codable, Sendable, Hashable {
  public var address: HistoryAddress
  public var column: Int

  public init(address: HistoryAddress, column: Int) {
    self.address = address
    self.column = column
  }
}

/// A client-local selection to copy from the service's grid. Screen rows
/// carry the versions the client saw; history rows cannot change within
/// a generation and need none.
public struct CopySelectionRequest: Codable, Sendable, Equatable {
  public enum Unit: String, Codable, Sendable { case character, word, line }

  /// Copied text above this fails with `resourceLimit`; never truncated.
  public static let maxTextBytes = 8 << 20
  /// Screen rows a request may list.
  public static let maxScreenRows = 1024

  public var pane: PaneID
  public var start: SelectionPoint
  public var end: SelectionPoint
  public var unit: Unit
  public var screenRowVersions: [RowIdentity]

  public init(
    pane: PaneID,
    start: SelectionPoint,
    end: SelectionPoint,
    unit: Unit,
    screenRowVersions: [RowIdentity]
  ) {
    self.pane = pane
    self.start = start
    self.end = end
    self.unit = unit
    self.screenRowVersions = screenRowVersions
  }
}

public struct MuxTheme: Codable, Sendable, Equatable {
  public var palette: FramePalette
  public var dark: Bool

  public init(palette: FramePalette, dark: Bool) {
    self.palette = palette
    self.dark = dark
  }

  public var isValid: Bool { palette.isValid }
}

public struct SearchResult: Codable, Sendable, Equatable {
  public var matchCount: Int
  public var selected: Int?

  public init(matchCount: Int, selected: Int?) {
    self.matchCount = matchCount
    self.selected = selected
  }

  /// No search: nothing matched, nothing selected.
  public static let empty = SearchResult(matchCount: 0, selected: nil)
}

public enum MuxReply: Codable, Sendable, Equatable {
  case ok
  case status(ServiceStatus)
  case workspaces([WorkspaceSummary])
  /// Complete scoped graph; nil means no published workspace.
  case workspaceGraph(WorkspaceSnapshot?)
  case created(WorkspaceSnapshot)
  case createdFromTemplate(WorkspaceSnapshot, WorkspaceTemplateOutcome)
  case savedLayoutState(SavedLayoutState)
  case savedOutputPage(SavedOutputPage)
  case historyRows(HistoryRows)
  case attached(attachment: AttachmentID, workspace: WorkspaceSnapshot)
  case layout(WorkspaceSnapshot)
  case pane(PaneID)
  case search(SearchResult)
  case inbox(InboxPage)
  case attention(AttentionLocation)
  case link(MuxLink?)
  case commandOutput(CommandOutput?)
  case copied(String)
  case imageChunk(MuxImageChunk)
}

/// A link found by `MuxCommand.link`.
public struct MuxLink: Codable, Sendable, Equatable {
  public var url: String
  /// Cells it covers, as history addresses (same generation as the query).
  public var start: HistoryAddress
  public var startColumn: Int
  public var end: HistoryAddress
  public var endColumn: Int

  public init(
    url: String,
    start: HistoryAddress,
    startColumn: Int,
    end: HistoryAddress,
    endColumn: Int
  ) {
    self.url = url
    self.start = start
    self.startColumn = startColumn
    self.end = end
    self.endColumn = endColumn
  }
}

/// A command's output found by `MuxCommand.commandOutput`: whole rows
/// from `start` through `end`, and their text (which may extend beyond
/// the rows a frame shows).
public struct CommandOutput: Codable, Sendable, Equatable {
  public var start: HistoryAddress
  public var end: HistoryAddress
  public var text: String

  public init(start: HistoryAddress, end: HistoryAddress, text: String) {
    self.start = start
    self.end = end
    self.text = text
  }
}

// MARK: Input

public struct MuxKeyModifiers: OptionSet, Codable, Sendable, Hashable {
  public var rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let shift = MuxKeyModifiers(rawValue: 1 << 0)
  public static let alt = MuxKeyModifiers(rawValue: 1 << 1)
  public static let control = MuxKeyModifiers(rawValue: 1 << 2)
}

public enum MuxKey: Codable, Sendable, Hashable {
  case character(UInt32)
  case enter, tab, backspace, escape
  case up, down, left, right
  case home, end, pageUp, pageDown, insert, delete
  case function(Int)
  /// Requires `ServiceFeatures.keypadKeys`.
  case keypad(MuxKeypadKey)
}

public enum MuxKeypadKey: String, Codable, CaseIterable, Sendable, Hashable {
  case zero, one, two, three, four, five, six, seven, eight, nine
  case decimal, divide, multiply, subtract, add, enter, equal, separator
  case left, right, up, down, pageUp, pageDown, home, end, insert, delete
  case begin
}

public struct MuxMouse: Codable, Sendable, Hashable {
  public enum Action: String, Codable, Sendable { case press, release, motion }
  public enum Button: String, Codable, Sendable {
    case left, middle, right, none, wheelUp, wheelDown, wheelLeft, wheelRight
  }

  public var action: Action
  public var button: Button
  public var column: Int
  public var row: Int
  public var modifiers: MuxKeyModifiers

  public init(
    _ action: Action,
    _ button: Button,
    column: Int,
    row: Int,
    modifiers: MuxKeyModifiers = []
  ) {
    self.action = action
    self.button = button
    self.column = column
    self.row = row
    self.modifiers = modifiers
  }
}

/// Semantic input; the service encodes it using authoritative pane modes.
public enum MuxInput: Codable, Sendable, Hashable {
  case text(String)
  case key(MuxKey, MuxKeyModifiers)
  case focus(Bool)
  /// A pointer event, encoded only while the pane's program enabled mouse
  /// reporting (`mouseReporting`). Coordinates are viewport cells.
  case mouse(MuxMouse)
  /// Click-to-move: arrow keys that move the shell's cursor to the cell,
  /// sent only while the shell edits a command line there (OSC 133;
  /// `shellIntegration`). Nothing is written otherwise.
  case moveCursor(HistoryAddress, column: Int)
  /// The user pasted from the clipboard while the program asked for kitty
  /// paste events (`SupportedViewModes.kittyPasteEvents`): the service
  /// reports these available types instead of typing (`kittyClipboard`).
  case clipboardPaste(types: [String])
  /// A native drag over the pane (`dropTargets`).
  case drag(MuxDrag)
  /// One bounded paste (at most `maxPasteChunkBytes`), admitted or
  /// refused whole and bracketed per the pane's modes. Larger pastes use
  /// the `pasteBegin`/`pasteChunk`/`pasteEnd` records.
  case paste(String)
}

extension MuxInput {
  /// Arrow presses a `moveCursor` may write, and their reserved bytes
  /// (three per press, the longest arrow encoding).
  public static let maxCursorMoves = 1024
  public static let moveCursorBytes = 3 * maxCursorMoves
}

public enum InputPayload: Codable, Sendable, Equatable {
  case input(MuxInput)
  /// Starts a paste fixed to this record's pane and attachment.
  case pasteBegin(id: UInt64)
  case pasteChunk(id: UInt64, text: String)
  case pasteEnd(id: UInt64)
  /// Abandons a paste: unstarted chunks are discarded and the envelope is
  /// closed, so later input is no longer deferred behind it.
  case pasteCancel(id: UInt64)
}

public struct InputRecord: Codable, Sendable, Equatable {
  /// Per attachment, starting at 1 and increasing by one. The service
  /// drops duplicates (at or below its watermark) and rejects gaps.
  public var sequence: UInt64
  public var attachment: AttachmentID
  public var pane: PaneID
  public var payload: InputPayload

  public init(
    sequence: UInt64,
    attachment: AttachmentID,
    pane: PaneID,
    payload: InputPayload
  ) {
    self.sequence = sequence
    self.attachment = attachment
    self.pane = pane
    self.payload = payload
  }
}

// MARK: Envelopes

public enum ClientMessage: Codable, Sendable {
  case hello(Hello)
  case request(id: UInt64, command: MuxCommand)
  case input(InputRecord)
  /// Releases transport credit for the pane's in-flight frame. A frame of
  /// any other attachment releases nothing.
  case frameAck(pane: PaneID, revision: UInt64, attachment: AttachmentID)
  /// The consumer took one `inbox` event (inbox flow control).
  case inboxAck(revision: UInt64, token: UUID? = nil)
  /// With `ServiceFeatures.frameDeltas`: a delta could not be applied, so
  /// the next frame of the pane must be complete.
  /// It also releases the credit of `revision`, the refused delta, in
  /// place of a `frameAck`: an acknowledgement would adopt the refused
  /// frame as the base before this request arrived.
  case requestFullFrame(
    pane: PaneID,
    revision: UInt64,
    attachment: AttachmentID
  )
}

public enum MuxEvent: Codable, Sendable {
  /// JSON-encoded automation presentation value, never executable code.
  case automation(Data)
  case frame(PaneFrame)
  /// A frame against an installed base (JSON clients with `frameDeltas`).
  /// Consumers of `MuxConnection` only ever see `frame`.
  case frameDelta(FrameDelta)
  case layout(WorkspaceSnapshot)
  /// `truncated`: an explicit end had to force-kill the processes, so
  /// final output may be incomplete.
  case paneExited(PaneID, status: Int32, truncated: Bool)
  case title(PaneID, String)
  /// The pane's foreground program changed: a bare name (`ProgramName`),
  /// empty when unknown. Only to clients with `paneProgram`.
  case program(PaneID, String)
  case bell(PaneID)
  /// An unsubscribed pane in another tab of the attached workspace
  /// changed. Sent once until it is subscribed again.
  case activity(PaneID)
  /// Initial visible frames are installed. Hidden panes are not listed.
  case ready(ReadyNotice)
  /// The lease ended without this client asking (e.g. another client
  /// released it, or the workspace ended).
  case detached(reason: String)
  case paste(id: UInt64, state: PasteState)
  /// A frame could not be exported; the session is preserved.
  case frameUnavailable(PaneID, MuxError)
  /// Observers only (`observeWorkspaces`).
  case workspaces([WorkspaceSummary])
  /// Complete scoped graph; nil means no published workspace.
  case workspaceGraph(WorkspaceSnapshot?)
  /// Subscribers only (`subscribeInbox`), after reduction.
  case inbox(InboxUpdate)
  /// The controller only, with `ClientCapabilities.clipboardRequests`.
  case clipboardRead(MuxClipboardRead)
  case clipboardWrite(MuxClipboardWrite)
  /// Shell-integration marks of a subscribed pane, to clients with
  /// `ClientCapabilities.semanticMarks` (docs/specs/swiftmux.md §14.5).
  case semantics(PaneSemantics)
}

public enum PasteState: String, Codable, Sendable {
  case completed, aborted, partial
}

public enum ServerMessage: Codable, Sendable {
  case welcome(Welcome)
  case rejected(MuxError)
  case reply(id: UInt64, result: MuxResult)
  /// Admission to the ordered writer, not execution by the shell. A
  /// duplicate is acknowledged again without being written.
  case inputAck(sequence: UInt64, error: MuxError?)
  case event(MuxEvent)
}

public enum MuxResult: Codable, Sendable, Equatable {
  case success(MuxReply)
  case failure(MuxError)

  public func get() throws(MuxError) -> MuxReply {
    switch self {
    case let .success(r): return r
    case let .failure(e): throw e
    }
  }
}
