import Darwin
import Dispatch
import Foundation
import SwiftMuxGuardian
import SwiftMuxService
import SwifttyJS

// No command-line bootstrap or fallback. Only the guardian can supply the
// one-use admission token through its private inherited descriptor.
guard CommandLine.arguments.count == 1 else { exit(64) }
do {
  let bootstrap = try GuardianWorkerBootstrap.read()
  let launcher = URL(fileURLWithPath: CommandLine.arguments[0])
    .standardizedFileURL.deletingLastPathComponent()
    .appendingPathComponent("swmux-launcher").path
  let host = try WorkspaceWorkerHost(
    workspace: bootstrap.workspace,
    launcherPath: launcher,
    peerRequirement: bootstrap.peerRequirement,
    connect: { queue, handlers in
      try bootstrap.connect(queue: queue, handlers: handlers)
    },
    ready: { _ in },
    unavailable: { _ in exit(75) },
    candidate: bootstrap.migration,
    limits: .userConfigured(),
    javaScriptDirectory: automationDirectory(),
    preferredShell: MuxServiceConfiguration.userPreferredShell,
    // Retired after a planned replacement: the guardian keeps every process.
    // Keep answering frozen frontends while gateway relays move to the
    // candidate, then leave (the guardian's grace is longer).
    retired: {
      DispatchQueue.global().asyncAfter(deadline: .now() + 15) { exit(0) }
    }
  )
  withExtendedLifetime(host) { dispatchMain() }
} catch {
  FileHandle.standardError.write(
    Data("swiftmux-worker: bootstrap or initialization failed\n".utf8)
  )
  exit(78)
}

/// The settings directory (`JavaScriptConfiguration.defaultDirectory`), as
/// the app provisions it (docs/specs/javascript.md §2.1).
/// SwifttyJS's resources must ship with this build: without them provisioning
/// would trap, so the workspace runs without automation instead.
func automationDirectory() -> URL? {
  let name = "swiftty_SwifttyJS.bundle"
  let bundled = [Bundle.main.resourceURL, Bundle.main.bundleURL]
    .compactMap { $0?.appendingPathComponent(name) }
    .contains { Bundle(url: $0) != nil }
  guard bundled else {
    FileHandle.standardError.write(
      Data("swiftmux-worker: no \(name); config.js is not loaded\n".utf8)
    )
    return nil
  }
  return JavaScriptConfiguration.defaultDirectory
}
