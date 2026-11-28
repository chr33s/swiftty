import AppKit
import SwiftMuxClient
import SwiftMuxProtocol
import SwifttyCore

/// A workspace list and the service instance its identities belong to.
struct WorkspaceListing: Sendable {
  var server: ServerInstanceID?
  var workspaces: [WorkspaceSummary]
  /// Gateway inventory retains entries even without usable worker metadata.
  /// There is no single worker server identity for an aggregate listing.
  var gatewayRecords: [GatewayWorkspaceRecord]? = nil
  /// Saved layouts (spec.durability.md §12.2); nil outside gateway mode or
  /// when the gateway cannot list them.
  var saved: SavedWorkspaceList? = nil

  /// Saved records that can open as new workspaces.
  var reopenable: [SavedWorkspaceListing] {
    saved?.workspaces.filter { $0.state == .saved || $0.state == .unavailable }
      ?? []
  }
}

extension MuxWorkspaceController {
  static func makeWorkspaceWindow(
    configuration: Configuration = Configuration()
  ) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(
        x: 0,
        y: 0,
        width: configuration.windowWidth ?? 900,
        height: configuration.windowHeight ?? 600
      ),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "swiftty"
    window.tabbingMode = .disallowed
    window.center()
    return window
  }

  /// Attaches to `selector` (creating a workspace when nil) in a new window
  /// on the connection `createConnection` makes (a gateway route, or an
  /// in-process service in tests). With `expectedLease`, takes it over from
  /// its current holder; callers pass it only after the user confirmed.
  static func open(
    _ selector: WorkspaceSelector?,
    configuration: Configuration,
    takeover expectedLease: UInt64? = nil,
    createConnection: @MainActor () async throws -> MuxConnection,
    beforeReturnForTesting: (
      @MainActor (MuxWorkspaceController) async -> Void
    )? = nil,
  ) async throws -> MuxWorkspaceController {
    try Task.checkCancellation()
    let connection = try await createConnection()
    do {
      return try await open(
        selector,
        configuration: configuration,
        connection: connection,
        takeover: expectedLease,
        beforeReturnForTesting: beforeReturnForTesting,
      )
    } catch {
      await connection.close()
      throw error
    }
  }

  /// Through the durable gateway. Never creates a workspace as a side effect
  /// of a failed route selection.
  static func open(
    _ selector: WorkspaceSelector,
    configuration: Configuration,
    gateway: MuxGatewayConnection,
    takeover expectedLease: UInt64? = nil
  ) async throws -> MuxWorkspaceController {
    let routed = try await gateway.openWorkspace(
      selector,
      role: .controller,
      capabilities: clientCapabilities
    )
    do {
      let controller = try await open(
        .id(routed.workspace),
        configuration: configuration,
        connection: routed.connection,
        takeover: expectedLease
      )
      controller.gateway = gateway
      return controller
    } catch {
      await routed.connection.close()
      throw error
    }
  }

  /// Prepare the destination window first, then retire the source. A refused
  /// lease/takeover keeps the previous window and its connection intact.
  static func replace(
    _ current: MuxWorkspaceController?,
    with selector: WorkspaceSelector,
    configuration: Configuration,
    gateway: MuxGatewayConnection,
    takeover expectedLease: UInt64? = nil
  ) async throws -> MuxWorkspaceController {
    try Task.checkCancellation()
    guard current?.isClosed != true else { throw CancellationError() }
    let routed = try await gateway.openWorkspace(
      selector,
      role: .controller,
      capabilities: clientCapabilities
    )
    let controller = try await replace(
      current,
      with: .id(routed.workspace),
      configuration: configuration,
      connection: routed.connection,
      takeover: expectedLease
    )
    if current?.gateway !== gateway { controller.reconnectGateway = nil }
    controller.gateway = gateway
    return controller
  }

  static func listing(
    gateway: MuxGatewayConnection
  ) async throws -> WorkspaceListing {
    let records = try await gateway.listWorkspaces()
    // Saved layouts never block the live listing.
    let saved = try? await gateway.savedWorkspaces()
    return WorkspaceListing(
      server: nil,
      workspaces: records.compactMap(\.summary),
      gatewayRecords: records,
      saved: saved
    )
  }

  /// Workspaces known to the service (no lease needed).
  static func listWorkspaces(
    createConnection: @MainActor () async throws -> MuxConnection
  ) async throws -> [WorkspaceSummary] {
    try await listing(createConnection: createConnection).workspaces
  }

  /// Workspaces known to one service connection, with the instance they
  /// belong to.
  static func listing(
    createConnection: @MainActor () async throws -> MuxConnection
  ) async throws -> WorkspaceListing {
    let connection = try await createConnection()
    do {
      // An interactive chooser must return control if the service stops replying.
      let reply = try await connection.execute(
        .listWorkspaces,
        timeout: .seconds(5)
      )
      guard case let .workspaces(list) = reply else {
        throw MuxError(.invalidRequest, "unexpected workspace-list reply")
      }
      let server = await connection.welcome?.server
      await connection.close()
      return WorkspaceListing(server: server, workspaces: list)
    } catch {
      await connection.close()
      throw error
    }
  }

  /// Opens `selector` on the new `connection` and only then leaves
  /// `current` (the window it replaces). A failed attach
  /// (`leaseHeld` before a confirmed takeover, `staleRevision`, …)
  /// closes `connection` and leaves `current` with its window and lease.
  static func replace(
    _ current: MuxWorkspaceController?,
    with selector: WorkspaceSelector,
    configuration: Configuration,
    connection: MuxConnection,
    takeover expectedLease: UInt64? = nil,
    role: AttachmentRole = .controller,
  ) async throws -> MuxWorkspaceController {
    let controller: MuxWorkspaceController
    do {
      guard current?.isClosed != true else { throw CancellationError() }
      controller = try await open(
        selector,
        configuration: configuration,
        connection: connection,
        takeover: expectedLease,
        role: role,
      )
    } catch {
      await connection.close()
      throw error
    }
    controller.gateway = current?.gateway
    controller.reconnectGateway = current?.reconnectGateway
    do {
      try Task.checkCancellation()
      if let current {
        guard !current.isClosed else { throw CancellationError() }
        await current.detach()
        try Task.checkCancellation()
        current.close()
      }
    } catch {
      await controller.detach()
      controller.close()
      throw error
    }
    return controller
  }

  func notice(_ message: String) {
    if let hook = confirmDestructive {
      Task { _ = await hook(message) }
      return
    }
    let alert = NSAlert()
    alert.messageText = message
    if let window {
      alert.beginSheetModal(for: window)
    } else {
      alert.runModal()
    }
  }

}
