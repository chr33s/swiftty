import Foundation
import SessionCore
import SwiftMuxProtocol

/// Bounded, typed failure codes. Never carries stack traces or secrets.
public enum RSTErrorCode: String, Hashable, Sendable, Codable {
  case malformed
  case unsupported
  case notAttached
  case unauthorized
  case expired
  case unknownSession
  case wrongInstance
  case staleEpoch
  /// Another writer still has admitted input; takeover refused.
  case writerBusy
  case inputWrongWriter
  case inputGap
  case inputConflict
  case inputBackpressure
  case inputInvalid
  case limitExceeded
  case sessionExited
  case internalError
  /// `CopySelection`: a selected screen row changed since the client saw it.
  case selectionChanged
  /// `CopySelection`: the history generation changed or a row was evicted.
  case historyUnavailable
  /// `CopySelection`: another copy is still in flight on this attachment.
  case busy

  public init(_ rejection: HostInputLedger.Rejection) {
    switch rejection {
    case .wrongWriter: self = .inputWrongWriter
    case .gap: self = .inputGap
    case .conflict: self = .inputConflict
    case .backpressure: self = .inputBackpressure
    case .invalid: self = .inputInvalid
    }
  }
}

/// RST/1 control-stream messages (spec §7.2).
public enum ControlMessage: Hashable, Sendable {
  case attach(Attach)
  case attached(Attached)
  case input(Input)
  case inputAck(epoch: UInt64, sequence: UInt64)
  case screenAck(epoch: UInt64, screenRevision: UInt64)
  case ping(epoch: UInt64, nonce: UInt64)
  case pong(epoch: UInt64, nonce: UInt64)
  case detach(epoch: UInt64)
  case detached(epoch: UInt64)
  case terminate(epoch: UInt64)
  case terminated(epoch: UInt64)
  case sessionExited(epoch: UInt64, status: Int32, finalScreenRevision: UInt64)
  /// Client to host, with `historyViewport`: move this attachment's own
  /// window through the session's history by `lines` (positive reveals
  /// older lines). The host clamps it; input returns it to live output.
  case viewport(epoch: UInt64, lines: Int64)
  /// Client to host, with `screenDeltas`: a delta could not be applied;
  /// discard delta state and send a full screen of current state (§7.4).
  /// It also acknowledges `screenRevision`, the refused delta, so its
  /// stream retires; a separate `ScreenAck` would first make that screen
  /// the host's base.
  case requestFullScreen(epoch: UInt64, screenRevision: UInt64)
  /// Client to host, with `copySelection` (§7.5).
  case copySelection(CopySelection)
  /// Host to client: one ordered piece of a copy's text.
  case copyChunk(epoch: UInt64, requestID: UInt64, index: UInt64, text: String)
  /// Host to client: ends a copy, with its total bytes or a failure.
  case copyResult(
    epoch: UInt64,
    requestID: UInt64,
    totalBytes: UInt64?,
    error: RSTErrorCode?
  )
  /// Host to client, with `layoutControl`: the workspace's tabs and panes,
  /// on attaching and whenever they change (§7.6).
  case layout(epoch: UInt64, RemoteLayout)
  /// Client to host, with `layoutControl`: change the layout (§7.6).
  case layoutAction(epoch: UInt64, requestID: UInt64, LayoutAction)
  /// Host to client: a `LayoutAction` was applied, or why not.
  case layoutResult(epoch: UInt64, requestID: UInt64, error: RSTErrorCode?)
  /// With `kittyGraphics`: send these images again, as `variant`
  /// (after client eviction, a missed alias or a path change). Key 0 is
  /// never issued: a request for it alone only changes the variant.
  case imageRequest(epoch: UInt64, keys: [UInt64], variant: ImageVariant)
  /// With `kittyGraphics`: `key` has the pixels of `digest`, which the
  /// client listed in its inventory or already received.
  case imageAlias(epoch: UInt64, key: UInt64, digest: String)
  /// With `kittyGraphics`: send these images once as `variant`, without
  /// changing the attachment's variant (a tap on an image while images
  /// are off, docs/specs/graphics.md §16.4).
  case imageLoad(epoch: UInt64, keys: [UInt64], variant: ImageVariant)
  /// With `kittyGraphics`: the client's cell size in device pixels
  /// changed after `Attach` (layout, rotation, font size). The host gives
  /// the pane's PTY the new pixel size (docs/specs/graphics.md §16.2).
  case cellSize(epoch: UInt64, width: Int, height: Int)
  /// With `observe`: who controls the workspace (§7.7).
  case leaseState(epoch: UInt64, LeaseState)
  /// With `observe`: an observer asks to become the controller (§7.7).
  case takeControl(epoch: UInt64, expectedLease: UInt64)
  case error(RSTError)

  /// Bytes of text in one `CopyChunk`, under the control-record limit.
  public static let maxCopyChunkBytes = 48 * 1024
  /// Total text one copy may return; never truncated.
  public static let maxCopyBytes = 2 * 1024 * 1024
  /// Screen rows one `CopySelection` may list.
  public static let maxCopyScreenRows = 1024

  /// A selection in absolute history rows (§7.5).
  public struct CopySelection: Hashable, Sendable {
    /// The same units, and wire names, as SwiftMux's copy request.
    public typealias Unit = CopySelectionRequest.Unit

    public var attachmentEpoch: UInt64
    public var requestID: UInt64
    public var generation: UInt64
    public var alternateScreen: Bool
    public var startRow: UInt64
    public var startColumn: UInt64
    public var endRow: UInt64
    public var endColumn: UInt64
    public var unit: Unit
    /// `[row, version]` of selected screen rows as the client saw them.
    public var screenRowVersions: [[UInt64]]

    public init(
      attachmentEpoch: UInt64,
      requestID: UInt64,
      generation: UInt64,
      alternateScreen: Bool,
      startRow: UInt64,
      startColumn: UInt64,
      endRow: UInt64,
      endColumn: UInt64,
      unit: Unit,
      screenRowVersions: [[UInt64]]
    ) {
      self.attachmentEpoch = attachmentEpoch
      self.requestID = requestID
      self.generation = generation
      self.alternateScreen = alternateScreen
      self.startRow = startRow
      self.startColumn = startColumn
      self.endRow = endRow
      self.endColumn = endColumn
      self.unit = unit
      self.screenRowVersions = screenRowVersions
    }
  }

  /// Largest `viewport` movement one message may request.
  public static let maxViewportLines: Int64 = 1_000_000

  /// Controller (the default) or observer (`observe`, §7.7).
  public enum Role: String, Codable, Hashable, Sendable {
    case controller, observer
  }

  /// The workspace's lease as an observer sees it (§7.7).
  public struct LeaseState: Hashable, Sendable {
    public var leaseGeneration: UInt64
    /// `local` or `remote`; nil when nothing holds the lease.
    public var holderTransport: String?
    /// The holder's frontend kind (`native`, `terminal`, …).
    public var holderFrontend: String?

    public init(
      leaseGeneration: UInt64,
      holderTransport: String? = nil,
      holderFrontend: String? = nil
    ) {
      self.leaseGeneration = leaseGeneration
      self.holderTransport = holderTransport
      self.holderFrontend = holderFrontend
    }
  }

  public struct Attach: Hashable, Sendable {
    public var sessionID: SessionID
    public var serverInstanceID: SessionCore.ServerInstanceID
    public var writerID: WriterID
    public var applicationToken: ApplicationToken
    /// Additions the client can receive (§5.3); empty from older clients.
    public var features: RSTFeatures
    /// With `kittyGraphics`: digests of images the client still holds for
    /// this session, so reattachment resends none of them.
    public var imageInventory: [String]
    /// With `kittyGraphics`: the image variant the client's path wants.
    public var imageVariant: ImageVariant
    /// The client's cell size in device pixels, for the program's pixel
    /// size reports and kitty graphics sizing; nil from older clients.
    public var cellWidth: Int?
    public var cellHeight: Int?
    /// With `observe`; nil is the controller.
    public var role: Role?

    public static let maxImageInventory = 256

    public init(
      sessionID: SessionID,
      serverInstanceID: SessionCore.ServerInstanceID,
      writerID: WriterID,
      applicationToken: ApplicationToken,
      features: RSTFeatures = [],
      imageInventory: [String] = [],
      imageVariant: ImageVariant = .full,
      cellWidth: Int? = nil,
      cellHeight: Int? = nil,
      role: Role? = nil
    ) {
      self.role = role
      self.cellWidth = cellWidth.map { min(max($0, 0), 4096) }
      self.cellHeight = cellHeight.map { min(max($0, 0), 4096) }
      self.sessionID = sessionID
      self.serverInstanceID = serverInstanceID
      self.writerID = writerID
      self.applicationToken = applicationToken
      self.features = features
      self.imageInventory = imageInventory
      self.imageVariant = imageVariant
    }
  }

  public struct Attached: Hashable, Sendable {
    public var attachmentEpoch: UInt64
    public var writerID: WriterID
    public var lastFullyAppliedInputSequence: UInt64
    /// An admitted operation whose bytes are not all written yet.
    public var partialInputSequence: UInt64?
    public var resizeRevision: UInt64
    /// Additions the host accepts; omitted (empty) from older hosts.
    public var features: RSTFeatures
    /// The role granted, with `observe`; nil is the controller.
    public var role: Role?

    public init(
      attachmentEpoch: UInt64,
      writerID: WriterID,
      lastFullyAppliedInputSequence: UInt64,
      partialInputSequence: UInt64? = nil,
      resizeRevision: UInt64,
      features: RSTFeatures = [],
      role: Role? = nil
    ) {
      self.role = role
      self.attachmentEpoch = attachmentEpoch
      self.writerID = writerID
      self.lastFullyAppliedInputSequence = lastFullyAppliedInputSequence
      self.partialInputSequence = partialInputSequence
      self.resizeRevision = resizeRevision
      self.features = features
    }
  }

  public struct Input: Hashable, Sendable {
    public var attachmentEpoch: UInt64
    public var sequence: UInt64
    public var operation: InputOperation

    public init(
      attachmentEpoch: UInt64,
      sequence: UInt64,
      operation: InputOperation
    ) {
      self.attachmentEpoch = attachmentEpoch
      self.sequence = sequence
      self.operation = operation
    }
  }

  public struct RSTError: Hashable, Sendable, Error {
    public var code: RSTErrorCode
    /// The input sequence concerned, if any.
    public var sequence: UInt64?
    /// Short fixed diagnostic; never user data.
    public var message: String?

    public init(
      _ code: RSTErrorCode,
      sequence: UInt64? = nil,
      message: String? = nil
    ) {
      self.code = code
      self.sequence = sequence
      self.message = message.map { String($0.prefix(200)) }
    }
  }

  public var typeName: String {
    switch self {
    case .attach: "Attach"
    case .attached: "Attached"
    case .input: "Input"
    case .inputAck: "InputAck"
    case .screenAck: "ScreenAck"
    case .ping: "Ping"
    case .pong: "Pong"
    case .detach: "Detach"
    case .detached: "Detached"
    case .terminate: "Terminate"
    case .terminated: "Terminated"
    case .sessionExited: "SessionExited"
    case .viewport: "Viewport"
    case .requestFullScreen: "RequestFullScreen"
    case .copySelection: "CopySelection"
    case .copyChunk: "CopyChunk"
    case .copyResult: "CopyResult"
    case .layout: "Layout"
    case .layoutAction: "LayoutAction"
    case .layoutResult: "LayoutResult"
    case .imageRequest: "ImageRequest"
    case .imageAlias: "ImageAlias"
    case .imageLoad: "ImageLoad"
    case .cellSize: "CellSize"
    case .leaseState: "LeaseState"
    case .takeControl: "TakeControl"
    case .error: "Error"
    }
  }

  /// The epoch a post-attachment message is scoped to.
  public var epoch: UInt64? {
    switch self {
    case .attach, .error: nil
    case let .attached(a): a.attachmentEpoch
    case let .input(i): i.attachmentEpoch
    case let .inputAck(e, _), let .screenAck(e, _), let .ping(e, _),
      let .pong(e, _), let .detach(e), let .detached(e), let .terminate(e),
      let .terminated(e), let .sessionExited(e, _, _), let .viewport(e, _),
      let .requestFullScreen(e, _), let .copyChunk(e, _, _, _),
      let .copyResult(e, _, _, _), let .layout(e, _),
      let .layoutAction(e, _, _), let .layoutResult(e, _, _),
      let .imageRequest(e, _, _), let .imageAlias(e, _, _),
      let .imageLoad(e, _, _), let .cellSize(e, _, _), let .leaseState(e, _),
      let .takeControl(e, _):
      e
    case let .copySelection(c): c.attachmentEpoch
    }
  }
}

extension ControlMessage: Codable {
  enum Keys: String, CodingKey {
    case type, sessionID, serverInstanceID, writerID, applicationToken,
      attachmentEpoch, lastFullyAppliedInputSequence, partialInputSequence,
      resizeRevision, sequence, operation, screenRevision, nonce, status,
      finalScreenRevision, code, message, features, lines, requestID,
      generation, alternateScreen, startRow, startColumn, endRow, endColumn,
      unit, screenRowVersions, index, text, totalBytes, error, layout, action,
      imageInventory, imageVariant, keys, key, digest, variant, cellWidth,
      cellHeight, role, leaseGeneration, holderTransport, holderFrontend,
      expectedLease
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    func u64(_ key: Keys) throws -> UInt64 {
      try c.decode(WireUInt64.self, forKey: key).value
    }
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "Attach":
      self = .attach(
        Attach(
          sessionID: try c.decode(SessionID.self, forKey: .sessionID),
          serverInstanceID: try c.decode(
            SessionCore.ServerInstanceID.self,
            forKey: .serverInstanceID
          ),
          writerID: try c.decode(WriterID.self, forKey: .writerID),
          applicationToken: try c.decode(
            ApplicationToken.self,
            forKey: .applicationToken
          ),
          features: RSTFeatures(
            names: try c.decodeIfPresent([String].self, forKey: .features) ?? []
          ),
          imageInventory: try {
            let inventory =
              try c.decodeIfPresent([String].self, forKey: .imageInventory)
              ?? []
            guard inventory.count <= Attach.maxImageInventory,
              inventory.allSatisfy({ $0.utf8.count == 64 })
            else {
              throw DecodingError.dataCorruptedError(
                forKey: .imageInventory,
                in: c,
                debugDescription: "image inventory"
              )
            }
            return inventory
          }(),
          imageVariant: try c.decodeIfPresent(
            ImageVariant.self,
            forKey: .imageVariant
          ) ?? .full,
          cellWidth: try c.decodeIfPresent(Int.self, forKey: .cellWidth),
          cellHeight: try c.decodeIfPresent(Int.self, forKey: .cellHeight),
          role: try c.decodeIfPresent(Role.self, forKey: .role)
        )
      )
    case "Attached":
      self = .attached(
        Attached(
          attachmentEpoch: try u64(.attachmentEpoch),
          writerID: try c.decode(WriterID.self, forKey: .writerID),
          lastFullyAppliedInputSequence: try u64(
            .lastFullyAppliedInputSequence
          ),
          partialInputSequence: try c.decodeIfPresent(
            WireUInt64.self,
            forKey: .partialInputSequence
          )?
          .value,
          resizeRevision: try u64(.resizeRevision),
          features: RSTFeatures(
            names: try c.decodeIfPresent([String].self, forKey: .features) ?? []
          ),
          role: try c.decodeIfPresent(Role.self, forKey: .role)
        )
      )
    case "LeaseState":
      func label(_ key: Keys) throws -> String? {
        let value = try c.decodeIfPresent(String.self, forKey: key)
        guard (value?.utf8.count ?? 0) <= 32 else {
          throw DecodingError.dataCorruptedError(
            forKey: key,
            in: c,
            debugDescription: "lease holder"
          )
        }
        return value
      }
      self = .leaseState(
        epoch: try u64(.attachmentEpoch),
        LeaseState(
          leaseGeneration: try u64(.leaseGeneration),
          holderTransport: try label(.holderTransport),
          holderFrontend: try label(.holderFrontend)
        )
      )
    case "TakeControl":
      self = .takeControl(
        epoch: try u64(.attachmentEpoch),
        expectedLease: try u64(.expectedLease)
      )
    case "Input":
      self = .input(
        Input(
          attachmentEpoch: try u64(.attachmentEpoch),
          sequence: try u64(.sequence),
          operation: try c.decode(InputOperation.self, forKey: .operation)
        )
      )
    case "InputAck":
      self = .inputAck(
        epoch: try u64(.attachmentEpoch),
        sequence: try u64(.sequence)
      )
    case "ScreenAck":
      self = .screenAck(
        epoch: try u64(.attachmentEpoch),
        screenRevision: try u64(.screenRevision)
      )
    case "Ping":
      self = .ping(epoch: try u64(.attachmentEpoch), nonce: try u64(.nonce))
    case "Pong":
      self = .pong(epoch: try u64(.attachmentEpoch), nonce: try u64(.nonce))
    case "Detach": self = .detach(epoch: try u64(.attachmentEpoch))
    case "Detached": self = .detached(epoch: try u64(.attachmentEpoch))
    case "Terminate": self = .terminate(epoch: try u64(.attachmentEpoch))
    case "Terminated": self = .terminated(epoch: try u64(.attachmentEpoch))
    case "SessionExited":
      self = .sessionExited(
        epoch: try u64(.attachmentEpoch),
        status: try c.decode(Int32.self, forKey: .status),
        finalScreenRevision: try u64(.finalScreenRevision)
      )
    case "Viewport":
      let lines = try c.decode(Int64.self, forKey: .lines)
      guard lines.magnitude <= Self.maxViewportLines.magnitude else {
        throw DecodingError.dataCorruptedError(
          forKey: .lines,
          in: c,
          debugDescription: "viewport movement too large"
        )
      }
      self = .viewport(epoch: try u64(.attachmentEpoch), lines: lines)
    case "RequestFullScreen":
      self = .requestFullScreen(
        epoch: try u64(.attachmentEpoch),
        screenRevision: try u64(.screenRevision)
      )
    case "CopySelection":
      let rows = try c.decode([[WireUInt64]].self, forKey: .screenRowVersions)
      guard rows.count <= Self.maxCopyScreenRows,
        rows.allSatisfy({ $0.count == 2 })
      else {
        throw DecodingError.dataCorruptedError(
          forKey: .screenRowVersions,
          in: c,
          debugDescription: "screen row versions"
        )
      }
      self = .copySelection(
        CopySelection(
          attachmentEpoch: try u64(.attachmentEpoch),
          requestID: try u64(.requestID),
          generation: try u64(.generation),
          alternateScreen: try c.decode(Bool.self, forKey: .alternateScreen),
          startRow: try u64(.startRow),
          startColumn: try u64(.startColumn),
          endRow: try u64(.endRow),
          endColumn: try u64(.endColumn),
          unit: try c.decode(CopySelection.Unit.self, forKey: .unit),
          screenRowVersions: rows.map { $0.map(\.value) }
        )
      )
    case "CopyChunk":
      let text = try c.decode(String.self, forKey: .text)
      guard text.utf8.count <= Self.maxCopyChunkBytes else {
        throw DecodingError.dataCorruptedError(
          forKey: .text,
          in: c,
          debugDescription: "copy chunk too long"
        )
      }
      self = .copyChunk(
        epoch: try u64(.attachmentEpoch),
        requestID: try u64(.requestID),
        index: try u64(.index),
        text: text
      )
    case "CopyResult":
      self = .copyResult(
        epoch: try u64(.attachmentEpoch),
        requestID: try u64(.requestID),
        totalBytes: try c.decodeIfPresent(WireUInt64.self, forKey: .totalBytes)?
          .value,
        error: try c.decodeIfPresent(RSTErrorCode.self, forKey: .error)
      )
    case "Layout":
      let layout = try c.decode(RemoteLayout.self, forKey: .layout)
      guard layout.isValid else {
        throw DecodingError.dataCorruptedError(
          forKey: .layout,
          in: c,
          debugDescription: "layout exceeds its limits"
        )
      }
      self = .layout(epoch: try u64(.attachmentEpoch), layout)
    case "LayoutAction":
      let action = try c.decode(LayoutAction.self, forKey: .action)
      guard action.isValid else {
        throw DecodingError.dataCorruptedError(
          forKey: .action,
          in: c,
          debugDescription: "invalid layout action"
        )
      }
      self = .layoutAction(
        epoch: try u64(.attachmentEpoch),
        requestID: try u64(.requestID),
        action
      )
    case "LayoutResult":
      self = .layoutResult(
        epoch: try u64(.attachmentEpoch),
        requestID: try u64(.requestID),
        error: try c.decodeIfPresent(RSTErrorCode.self, forKey: .error)
      )
    case "ImageRequest", "ImageLoad":
      let keys = try c.decode([WireUInt64].self, forKey: .keys)
      guard (1 ... 32).contains(keys.count) else {
        throw DecodingError.dataCorruptedError(
          forKey: .keys,
          in: c,
          debugDescription: "image request keys"
        )
      }
      let make = type == "ImageLoad" ? Self.imageLoad : Self.imageRequest
      self = make(
        try u64(.attachmentEpoch),
        keys.map(\.value),
        try c.decode(ImageVariant.self, forKey: .variant)
      )
    case "CellSize":
      let width = try c.decode(Int.self, forKey: .cellWidth)
      let height = try c.decode(Int.self, forKey: .cellHeight)
      guard (1 ... 4096).contains(width), (1 ... 4096).contains(height) else {
        throw DecodingError.dataCorruptedError(
          forKey: .cellWidth,
          in: c,
          debugDescription: "cell size"
        )
      }
      self = .cellSize(
        epoch: try u64(.attachmentEpoch),
        width: width,
        height: height
      )
    case "ImageAlias":
      let digest = try c.decode(String.self, forKey: .digest)
      guard digest.utf8.count == 64 else {
        throw DecodingError.dataCorruptedError(
          forKey: .digest,
          in: c,
          debugDescription: "image digest"
        )
      }
      self = .imageAlias(
        epoch: try u64(.attachmentEpoch),
        key: try u64(.key),
        digest: digest
      )
    case "Error":
      let message = try c.decodeIfPresent(String.self, forKey: .message)
      guard (message?.utf8.count ?? 0) <= 1024 else {
        throw DecodingError.dataCorruptedError(
          forKey: .message,
          in: c,
          debugDescription: "message too long"
        )
      }
      self = .error(
        RSTError(
          try c.decode(RSTErrorCode.self, forKey: .code),
          sequence: try c.decodeIfPresent(WireUInt64.self, forKey: .sequence)?
            .value,
          message: message
        )
      )
    default:
      // Unknown message types are rejected in version 1.
      throw DecodingError.dataCorruptedError(
        forKey: .type,
        in: c,
        debugDescription: "unknown message type"
      )
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Keys.self)
    try c.encode(typeName, forKey: .type)
    func u64(_ value: UInt64, _ key: Keys) throws {
      try c.encode(WireUInt64(value), forKey: key)
    }
    switch self {
    case let .attach(a):
      try c.encode(a.sessionID, forKey: .sessionID)
      try c.encode(a.serverInstanceID, forKey: .serverInstanceID)
      try c.encode(a.writerID, forKey: .writerID)
      try c.encode(a.applicationToken, forKey: .applicationToken)
      if !a.features.isEmpty {
        try c.encode(a.features.names, forKey: .features)
      }
      if !a.imageInventory.isEmpty {
        try c.encode(a.imageInventory, forKey: .imageInventory)
      }
      if a.imageVariant != .full {
        try c.encode(a.imageVariant, forKey: .imageVariant)
      }
      try c.encodeIfPresent(a.cellWidth, forKey: .cellWidth)
      try c.encodeIfPresent(a.cellHeight, forKey: .cellHeight)
      try c.encodeIfPresent(a.role, forKey: .role)
    case let .attached(a):
      try u64(a.attachmentEpoch, .attachmentEpoch)
      try c.encode(a.writerID, forKey: .writerID)
      try u64(a.lastFullyAppliedInputSequence, .lastFullyAppliedInputSequence)
      if let p = a.partialInputSequence { try u64(p, .partialInputSequence) }
      try u64(a.resizeRevision, .resizeRevision)
      if !a.features.isEmpty {
        try c.encode(a.features.names, forKey: .features)
      }
      try c.encodeIfPresent(a.role, forKey: .role)
    case let .leaseState(e, state):
      try u64(e, .attachmentEpoch)
      try u64(state.leaseGeneration, .leaseGeneration)
      try c.encodeIfPresent(state.holderTransport, forKey: .holderTransport)
      try c.encodeIfPresent(state.holderFrontend, forKey: .holderFrontend)
    case let .takeControl(e, expected):
      try u64(e, .attachmentEpoch)
      try u64(expected, .expectedLease)
    case let .input(i):
      try u64(i.attachmentEpoch, .attachmentEpoch)
      try u64(i.sequence, .sequence)
      try c.encode(i.operation, forKey: .operation)
    case let .inputAck(e, s):
      try u64(e, .attachmentEpoch)
      try u64(s, .sequence)
    case let .screenAck(e, r):
      try u64(e, .attachmentEpoch)
      try u64(r, .screenRevision)
    case let .ping(e, n), let .pong(e, n):
      try u64(e, .attachmentEpoch)
      try u64(n, .nonce)
    case let .detach(e), let .detached(e), let .terminate(e),
      let .terminated(e):
      try u64(e, .attachmentEpoch)
    case let .sessionExited(e, status, revision):
      try u64(e, .attachmentEpoch)
      try c.encode(status, forKey: .status)
      try u64(revision, .finalScreenRevision)
    case let .viewport(e, lines):
      try u64(e, .attachmentEpoch)
      try c.encode(lines, forKey: .lines)
    case let .requestFullScreen(e, revision):
      try u64(e, .attachmentEpoch)
      try u64(revision, .screenRevision)
    case let .copySelection(s):
      try u64(s.attachmentEpoch, .attachmentEpoch)
      try u64(s.requestID, .requestID)
      try u64(s.generation, .generation)
      try c.encode(s.alternateScreen, forKey: .alternateScreen)
      try u64(s.startRow, .startRow)
      try u64(s.startColumn, .startColumn)
      try u64(s.endRow, .endRow)
      try u64(s.endColumn, .endColumn)
      try c.encode(s.unit, forKey: .unit)
      try c.encode(
        s.screenRowVersions.map { $0.map { WireUInt64($0) } },
        forKey: .screenRowVersions
      )
    case let .copyChunk(e, request, index, text):
      try u64(e, .attachmentEpoch)
      try u64(request, .requestID)
      try u64(index, .index)
      try c.encode(text, forKey: .text)
    case let .copyResult(e, request, total, error):
      try u64(e, .attachmentEpoch)
      try u64(request, .requestID)
      if let total { try u64(total, .totalBytes) }
      try c.encodeIfPresent(error, forKey: .error)
    case let .layout(e, layout):
      try u64(e, .attachmentEpoch)
      try c.encode(layout, forKey: .layout)
    case let .layoutAction(e, request, action):
      try u64(e, .attachmentEpoch)
      try u64(request, .requestID)
      try c.encode(action, forKey: .action)
    case let .layoutResult(e, request, error):
      try u64(e, .attachmentEpoch)
      try u64(request, .requestID)
      try c.encodeIfPresent(error, forKey: .error)
    case let .imageRequest(e, keys, variant), let .imageLoad(e, keys, variant):
      try u64(e, .attachmentEpoch)
      try c.encode(keys.map { WireUInt64($0) }, forKey: .keys)
      try c.encode(variant, forKey: .variant)
    case let .imageAlias(e, key, digest):
      try u64(e, .attachmentEpoch)
      try u64(key, .key)
      try c.encode(digest, forKey: .digest)
    case let .cellSize(e, width, height):
      try u64(e, .attachmentEpoch)
      try c.encode(width, forKey: .cellWidth)
      try c.encode(height, forKey: .cellHeight)
    case let .error(error):
      try c.encode(error.code, forKey: .code)
      if let s = error.sequence { try u64(s, .sequence) }
      try c.encodeIfPresent(error.message, forKey: .message)
    }
  }
}

/// Additive RST/1 behaviour a host advertises in `Attached`. Older peers
/// ignore the field; names this build does not know are ignored.
public struct RSTFeatures: OptionSet, Hashable, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  /// `kp:<key>` key names. Clients send the main-keyboard key without it.
  public static let keypadKeys = RSTFeatures(rawValue: 1 << 0)
  /// The host accepts `Viewport` and presents the requested history
  /// window to this attachment only; the host's own view never moves.
  public static let historyViewport = RSTFeatures(rawValue: 1 << 1)
  /// Screens in the shared frame model, `SMXB/1` encodings 2 and 3
  /// (§6, §7.2).
  public static let paneFrames = RSTFeatures(rawValue: 1 << 2)
  /// Deltas against the last acknowledged screen; needs `paneFrames` (§7.4).
  public static let screenDeltas = RSTFeatures(rawValue: 1 << 3)
  /// `CopySelection`; needs `paneFrames` and `historyViewport` (§7.5).
  public static let copySelection = RSTFeatures(rawValue: 1 << 4)
  /// `Layout`, `LayoutAction` and `LayoutResult` (§7.6).
  public static let layoutControl = RSTFeatures(rawValue: 1 << 5)
  /// `wheel` input operations, reported while the program tracks the
  /// mouse; other mouse input stays local.
  public static let mouseWheel = RSTFeatures(rawValue: 1 << 6)
  /// Kitty graphics: frames carry `images` sections and pixels arrive on
  /// `KGIB/1` streams; needs `paneFrames` (docs/specs/graphics.md §16).
  public static let kittyGraphics = RSTFeatures(rawValue: 1 << 7)
  /// Observer attachments, `LeaseState` and `TakeControl` (§7.7).
  public static let observe = RSTFeatures(rawValue: 1 << 8)

  /// What every host and client must list: screens are shared frames,
  /// and scrolling reaches a mouse-tracking program as wheel input.
  public static let required: RSTFeatures = [.paneFrames, .mouseWheel]

  public static let supported: RSTFeatures = [
    .keypadKeys, .historyViewport, .paneFrames, .screenDeltas, .copySelection,
    .layoutControl, .mouseWheel, .kittyGraphics, .observe,
  ]

  private static let wireNames: [(String, RSTFeatures)] = [
    ("keypadKeys", .keypadKeys), ("historyViewport", .historyViewport),
    ("paneFrames", .paneFrames), ("screenDeltas", .screenDeltas),
    ("copySelection", .copySelection), ("layoutControl", .layoutControl),
    ("mouseWheel", .mouseWheel), ("kittyGraphics", .kittyGraphics),
    ("observe", .observe),
  ]

  /// What both peers listed, with dependent features dropped when the
  /// feature they need is missing.
  public func agreed(with other: RSTFeatures) -> RSTFeatures {
    var both = intersection(other)
    if !both.contains(.paneFrames) {
      both.subtract([.screenDeltas, .copySelection, .kittyGraphics])
    }
    if !both.contains(.historyViewport) { both.remove(.copySelection) }
    return both
  }

  public init(names: [String]) {
    self = Self.wireNames.reduce(into: []) { result, entry in
      if names.contains(entry.0) { result.insert(entry.1) }
    }
  }

  public var names: [String] {
    Self.wireNames.compactMap { contains($0.1) ? $0.0 : nil }
  }
}
