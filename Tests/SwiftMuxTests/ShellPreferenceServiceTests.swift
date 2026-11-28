import Foundation
import SwiftMuxClient
import SwiftMuxProtocol
@testable import SwiftMuxService
import SwifttyConfig
import Synchronization
import Testing
import TestSupport

/// The workspace keeps the launch before the frontend's preferred shell
/// (`NewWorkspaceRequest.baseLaunch`) and reads the preference from the
/// frontend's settings file (`configPath`), so a cleared preference gives
/// the plain default and `--config` reaches new tabs and splits.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ShellPreferenceServiceTests {
  private func echo(_ word: String) -> LaunchSpec {
    var spec = shellLaunch()
    spec.command = ["/bin/sh", "-c", "echo \(word); exec cat"]
    return spec
  }

  private func shows(
    _ h: Harness,
    _ pane: PaneID,
    _ word: String
  ) async throws -> Bool {
    for _ in 0 ..< 200 {
      if await h.service.screenLines(pane)?
        .contains(where: { $0.contains(word) }) == true
      {
        return true
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    return false
  }

  private func newTab(_ c: MuxConnection) async throws -> PaneID {
    guard
      case let .layout(ws) = try await c.execute(
        .newTab(name: nil, launch: nil)
      ), let tab = ws.tabs.last
    else { throw MuxError(.invalidRequest, "unexpected reply") }
    return tab.activePane
  }

  private func withService(
    _ preferredShell: @escaping PreferredShellSource,
    _ body: (Harness, MuxConnection) async throws -> Void
  ) async throws {
    var configuration = MuxServiceConfiguration(
      launcherPath: try launcherPath()
    )
    configuration.preferredShell = preferredShell
    let h = try Harness(configuration: configuration)
    let c = try await h.connect()
    try await RuntimeFixture.withCleanup {
      try await body(h, c)
    } cleanup: {
      _ = try? await c.execute(.endAllWorkspaces, timeout: .seconds(1))
      await c.close()
    }
  }

  @Test
  func `new tabs use the base launch and the frontend's settings file`()
    async throws
  {
    let paths = Mutex<[String?]>([])
    let preferred = Mutex<PreferredShellLaunch?>(nil)
    try await withService({ path in
      paths.withLock { $0.append(path) }
      return preferred.withLock { $0 }
    }) { h, c in
      guard
        case let .created(ws) = try await c.execute(
          .newWorkspace(
            NewWorkspaceRequest(
              launch: echo("resolved-shell"),
              baseLaunch: echo("base-launch"),
              configPath: "/settings/config.jsonc"
            )
          )
        )
      else { throw MuxError(.invalidRequest, "unexpected reply") }
      #expect(try await shows(h, ws.tabs[0].activePane, "resolved-shell"))
      try await c.attachAndShow(.id(ws.id))
      // No preference (cleared in Settings): the plain default, never the
      // shell the first pane was resolved to.
      #expect(try await shows(h, try await newTab(c), "base-launch"))
      #expect(paths.withLock { $0 } == ["/settings/config.jsonc"])
      preferred.withLock {
        $0 = PreferredShellLaunch(command: [
          "/bin/sh", "-c", "echo preferred-shell; exec cat",
        ])
      }
      #expect(try await shows(h, try await newTab(c), "preferred-shell"))
    }
  }

  @Test
  func `older frontends keep the creation launch`() async throws {
    let paths = Mutex<[String?]>([])
    try await withService({ path in
      paths.withLock { $0.append(path) }
      return nil
    }) { h, c in
      guard
        case let .created(ws) = try await c.execute(
          .newWorkspace(NewWorkspaceRequest(launch: echo("creation-launch")))
        )
      else { throw MuxError(.invalidRequest, "unexpected reply") }
      try await c.attachAndShow(.id(ws.id))
      #expect(try await shows(h, try await newTab(c), "creation-launch"))
      #expect(paths.withLock { $0 } == [nil])
    }
  }

  /// Wire compatibility both ways: a request without the new fields
  /// decodes, and an older decoder ignores them.
  @Test
  func `request fields are optional on the wire`() throws {
    let old = try JSONDecoder()
      .decode(
        NewWorkspaceRequest.self,
        from: Data(
          #"{"columns":80,"rows":24,"launch":{"environment":{}},"remainOnExit":false}"#
            .utf8
        )
      )
    #expect(old.baseLaunch == nil)
    #expect(old.configPath == nil)
    let encoded = try JSONEncoder().encode(NewWorkspaceRequest())
    let keys = try #require(
      JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    )
    #expect(keys["baseLaunch"] == nil)
    #expect(keys["configPath"] == nil)
  }
}
