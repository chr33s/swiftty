#if os(macOS)
import Foundation
import MuxNavigation
import SwiftMuxClient
import SwiftMuxProtocol

/// `AttentionInboxService` over the durable gateway's native control
/// (docs/specs/attention.md §3.7): the XPC peer check and control handshake
/// are the authentication (step 3), and every metadata request is
/// lease-free. The gateway sends a reference only to the worker whose
/// service epoch it names, so that worker's epoch is the one the navigator
/// checks. Opening a pane is the frontend's own attachment
/// (`AttentionPaneOpener`).
///
/// A gateway that predates attention requests answers every one with
/// `unsupported` ("update required"); nothing is sent to it.
public struct GatewayAttentionService: AttentionInboxService {
  public let gateway: MuxGatewayConnection
  private let opener: any AttentionPaneOpener

  public init(gateway: MuxGatewayConnection, opener: any AttentionPaneOpener) {
    self.gateway = gateway
    self.opener = opener
  }

  /// The gateway instance, which no item names: navigation asks
  /// `serviceEpoch(for:)`.
  public func serviceEpoch() async throws(AttentionServiceError)
    -> ServerInstanceID
  {
    guard let identity = await gateway.identity else {
      throw .offline("The SwiftMux gateway is not connected.")
    }
    return identity
  }

  public func serviceEpoch(
    for reference: AttentionReference
  ) async throws(AttentionServiceError) -> ServerInstanceID {
    try await check()
    return reference.source.serviceEpoch
  }

  public func locate(
    _ reference: AttentionReference
  ) async throws(AttentionServiceError) -> AttentionLocation {
    guard case let .location(location) = try await run(.locate(reference))
    else { throw .other("unexpected reply") }
    return location
  }

  public func leaseState(
    of workspace: WorkspaceID
  ) async throws(AttentionServiceError) -> LeaseState {
    let records: [GatewayWorkspaceRecord]
    do { records = try await gateway.listWorkspaces() } catch {
      throw Self.map(error)
    }
    guard
      let summary = records.first(where: { $0.workspace == workspace })?.summary
    else { throw .notFound }
    return LeaseState(
      generation: summary.leaseGeneration,
      holder: summary.leaseHolder
    )
  }

  public func open(
    _ target: PaneTarget,
    takeover expectedLease: UInt64?
  ) async throws(AttentionServiceError) {
    guard !Task.isCancelled else { throw .other("Opening was cancelled.") }
    try await opener.open(target, takeover: expectedLease)
  }

  public func markSeen(
    _ reference: AttentionReference
  ) async throws(AttentionServiceError) {
    try await acknowledge(.markSeen(reference))
  }

  public func inbox(
    _ query: InboxQuery
  ) async throws(AttentionServiceError) -> InboxPage {
    guard case let .inbox(page) = try await run(.inbox(query)) else {
      throw .other("unexpected reply")
    }
    return page
  }

  public func snooze(
    _ reference: AttentionReference,
    until: Date?
  ) async throws(AttentionServiceError) {
    try await acknowledge(.snooze(reference, until: until))
  }

  public func markReviewed(
    _ reference: AttentionReference
  ) async throws(AttentionServiceError) {
    try await acknowledge(.markReviewed(reference))
  }

  /// The gateway connection is the app's, shared with its windows.
  public func close() async {}

  /// Fails early, before any lookup, on a gateway too old to answer.
  private func check() async throws(AttentionServiceError) {
    do { try await gateway.checkOpen() } catch { throw Self.map(error) }
    guard await gateway.features.contains(.attention) else {
      throw .unsupported(GatewayControlFeatures.attentionUpdateRequired)
    }
  }

  private func acknowledge(
    _ request: GatewayAttentionRequest
  ) async throws(AttentionServiceError) {
    guard case .acknowledged = try await run(request) else {
      throw .other("unexpected reply")
    }
  }

  private func run(
    _ request: GatewayAttentionRequest
  ) async throws(AttentionServiceError) -> GatewayAttentionReply {
    guard !Task.isCancelled else { throw .other("The request was cancelled.") }
    do { return try await gateway.attention(request) } catch {
      throw Self.map(error)
    }
  }

  static func map(_ error: any Error) -> AttentionServiceError {
    guard let error = error as? MuxError else {
      return .other(String(describing: error))
    }
    if error.code == .incompatibleVersion { return .unsupported(error.message) }
    return SMXAttentionService.map(error)
  }
}

/// Connects through the app's gateway connection for the one host it
/// represents (this Mac).
public struct GatewayAttentionConnector: AttentionServiceConnector {
  public typealias Connect = @Sendable () async throws -> MuxGatewayConnection
  private let connect: Connect
  private let opener: any AttentionPaneOpener

  public init(opener: any AttentionPaneOpener, connect: @escaping Connect) {
    self.opener = opener
    self.connect = connect
  }

  public func connect(
    to host: NavigationHost
  ) async throws(AttentionServiceError) -> any AttentionService {
    do {
      return GatewayAttentionService(
        gateway: try await connect(),
        opener: opener
      )
    } catch { throw GatewayAttentionService.map(error) }
  }
}
#endif
