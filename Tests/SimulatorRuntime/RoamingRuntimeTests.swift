import Foundation
import ScreenProtocol
import SessionCore
import SwiftMuxProtocol
import SwifttyCore
import TerminalSurface
import XCTest

/// Runs the direct-client roaming stack inside a simulator runtime against
/// the durable SwiftMux topology with roaming on the Mac: a signed guardian,
/// gateway and worker from this checkout, registered under fixture-unique
/// labels (Scripts/test-roaming-simulator.sh --identity ID).
/// The control socket stands in for the SSH exec hop, which needs the
/// user's SSH credentials.
final class RoamingRuntimeTests: XCTestCase {
  struct SocketBootstrapper: RemoteBootstrapper {
    let path: String

    func bootstrap(
      _ request: BootstrapRequest
    ) async throws -> BootstrapResponse {
      let reply = try await RuntimeSocket.exchange(
        path: path,
        request: BootstrapEnvelope.encode(request),
        maximumBodyBytes: RSTLimits.maxBootstrapEnvelopeBytes,
      )
      return try BootstrapEnvelope.decode(BootstrapResponse.self, from: reply)
    }
  }

  final class RecordingSink: PresentationSink, Sendable {
    private let recorder: RuntimePresentationRecorder<PresentationFrame>
    init(_ display: TerminalSession) {
      recorder = RuntimePresentationRecorder(
        install: { display.installPresentation($0) },
        snapshot: { display.snapshot().text },
      )
    }

    func install(_ frame: PresentationFrame) -> Bool { recorder.install(frame) }

    var summary: String { recorder.summary }
  }

  /// Waits until the screen has content and is unchanged for 750 ms.
  func settle(_ display: TerminalSession) async throws {
    try await RuntimeFixture.settle {
      display.snapshot().text.joined(separator: "\n")
    }
  }

  func waitFor(
    _ what: String,
    timeout: TimeInterval = 20,
    _ condition: () async -> Bool,
  ) async throws {
    try await RuntimeFixture.wait(what, timeout: .seconds(timeout), condition)
  }

  func testRoamingSessionSurvivesBackgroundingInSimulatorRuntime() async throws
  {
    let path = try XCTUnwrap(
      ProcessInfo.processInfo.environment["RST_CONTROL_SOCKET"],
      "run through Scripts/test-roaming-simulator.sh",
    )
    let display = TerminalSession(presentationColumns: 80, rows: 24)
    let sink = RecordingSink(display)
    let client = RoamingClient(
      bootstrapper: SocketBootstrapper(path: path),
      connector: QUICGrantConnector(),
      sink: sink,
    )
    let screen: @Sendable () -> String = {
      display.snapshot().text.joined(separator: "\n")
    }

    try await RuntimeFixture.withCleanup {
      try await client.start(.create(GridSize(columns: 80, rows: 24)))
      try await waitFor("active") { await client.state == .active }
      // Interactive shells may discard typeahead sent before the first
      // prompt is drawn; wait for a stable screen first.
      try await settle(display)
      _ = await client.submit(.text("export SIM_MARK=sim-$((6*7))"))
      _ = await client.submit(.key(SemanticKey(.enter)))
      try await settle(display)
      _ = await client.submit(.text("echo $SIM_MARK"))
      _ = await client.submit(.key(SemanticKey(.enter)))
      do {
        try await waitFor("first echo") { screen().contains("sim-42") }
      } catch {
        let status = await client.status
        XCTFail("status: \(status)\nscreen:\n\(screen())\n\(sink.summary)")
        throw error
      }

      // A10 analogue: background detaches, foreground reattaches to the
      // same retained shell and requires a full screen before input.
      await client.enterBackground()
      let backgrounded = await client.state
      XCTAssertEqual(backgrounded, .backgroundDetached)
      let refused = await client.submit(.text("x"))
      XCTAssertFalse(refused.isAccepted)
      await client.enterForeground()
      try await waitFor("reattached") { await client.state == .active }
      try await settle(display)
      _ = await client.submit(.text("echo again-$SIM_MARK"))
      _ = await client.submit(.key(SemanticKey(.enter)))
      try await waitFor("retained shell") { screen().contains("again-sim-42") }
    } cleanup: {
      await client.close(.terminate)
    }
  }

  /// RST/1 observers (docs/specs/roaming.md §7.7) in the simulator runtime:
  /// a second client opens the workspace as an observer, sees it, has its
  /// typing refused, then takes control and types into the same shell.
  func testObserverSeesTheWorkspaceAndTakesControl() async throws {
    let path = try XCTUnwrap(
      ProcessInfo.processInfo.environment["RST_CONTROL_SOCKET"],
      "run through Scripts/test-roaming-simulator.sh",
    )
    let first = TerminalSession(presentationColumns: 60, rows: 12)
    let owner = RoamingClient(
      bootstrapper: SocketBootstrapper(path: path),
      connector: QUICGrantConnector(),
      sink: RecordingSink(first),
    )
    let display = TerminalSession(presentationColumns: 60, rows: 12)
    let observer = RoamingClient(
      bootstrapper: SocketBootstrapper(path: path),
      connector: QUICGrantConnector(),
      sink: RecordingSink(display),
    )
    let screen: @Sendable () -> String = {
      display.snapshot().text.joined(separator: "\n")
    }
    var session: SessionID?
    try await RuntimeFixture.withCleanup {
      try await owner.start(.create(GridSize(columns: 60, rows: 12)))
      try await waitFor("owner active") { await owner.state == .active }
      try await settle(first)
      _ = await owner.submit(.text("echo owner-$((6*7))"))
      _ = await owner.submit(.key(SemanticKey(.enter)))
      try await waitFor("owner output") {
        first.snapshot().text.contains("owner-42")
      }
      session = await owner.status.sessionID
      await owner.close(.detach)
      let id = try XCTUnwrap(session)

      await observer.setObserver(true)
      try await observer.start(.resume(id))
      try await waitFor("observer active") { await observer.state == .active }
      let observing = await observer.status.observing
      XCTAssertTrue(observing)
      try await waitFor("observed screen") { screen().contains("owner-42") }
      let refused = await observer.submit(.text("x"))
      XCTAssertEqual(refused, .refused(.observing))
      try await waitFor("lease state") { await observer.status.lease != nil }

      let asked = await observer.takeControl()
      XCTAssertTrue(asked)
      try await waitFor("control") { await !observer.status.observing }
      _ = await observer.submit(.text("echo phone-$((6*8))"))
      _ = await observer.submit(.key(SemanticKey(.enter)))
      do {
        try await waitFor("phone input") { screen().contains("phone-48") }
      } catch {
        XCTFail("status: \(await observer.status)\nscreen:\n\(screen())")
        throw error
      }
    } cleanup: {
      await owner.close(.detach)
      await observer.close(.terminate)
    }
  }

  /// Shared frames (`paneFrames`/`screenDeltas`) and live selection on a
  /// presentation session: the selection follows the host window and is
  /// copied from the host once it reaches beyond the shown rows.
  func testSelectionBeyondTheWindowIsCopiedFromTheHost() async throws {
    let path = try XCTUnwrap(
      ProcessInfo.processInfo.environment["RST_CONTROL_SOCKET"],
      "run through Scripts/test-roaming-simulator.sh",
    )
    let display = TerminalSession(presentationColumns: 40, rows: 8)
    let client = RoamingClient(
      bootstrapper: SocketBootstrapper(path: path),
      connector: QUICGrantConnector(),
      sink: RecordingSink(display),
    )
    display.remoteCopyHandler = { selection, done in
      Task { done(try? await client.copySelection(selection)) }
    }
    let screen: @Sendable () -> String = {
      display.snapshot().text.joined(separator: "\n")
    }
    try await RuntimeFixture.withCleanup {
      try await client.start(.create(GridSize(columns: 40, rows: 8)))
      try await waitFor("active") { await client.state == .active }
      try await settle(display)
      _ = await client.submit(.text("seq 1 200; echo sim-done"))
      _ = await client.submit(.key(SemanticKey(.enter)))
      try await waitFor("output") { screen().contains("sim-done") }
      try await settle(display)
      // The host sends the shared frame model to this client.
      let frame = await client.currentPaneFrame
      XCTAssertNotNil(frame?.rowVersions)
      let shown = display.withState { $0.screenLines }
      display.mutate { state in
        state.setSelection(
          Selection(
            anchor: state.viewportPoint(row: 0, column: 0),
            head: state.viewportPoint(row: state.rows - 1, column: 39),
          )
        )
      }
      await client.scrollViewport(by: 3)
      try await waitFor("window moved") {
        display.withState { $0.presentationSelectionBeyondView } != nil
      }
      let text: String? = await withCheckedContinuation { continuation in
        DispatchQueue.main.async {
          display.copySelectedText { continuation.resume(returning: $0) }
        }
      }
      let expected = shown.map { line in
        var line = line
        while line.last == " " { line.removeLast() }
        return line
      }
      XCTAssertEqual(
        text?.split(separator: "\n", omittingEmptySubsequences: false)
          .map(String.init),
        expected,
      )
    } cleanup: {
      await client.close(.terminate)
    }
  }
}
