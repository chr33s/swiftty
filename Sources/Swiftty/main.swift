import AppKit
import Foundation
import SwiftMuxClient
import SwiftMuxGuardian
import Synchronization

// `swiftty --durable-sessions ...` installs and maintains the SwiftMux helpers
// without opening windows (Scripts/install.sh, maintenance tasks).
let arguments = CommandLine.arguments
let gatewayService: String?
do {
  gatewayService = try GatewayLaunchOptions.service(
    arguments: Array(arguments.dropFirst())
  )
} catch {
  FileHandle.standardError.write(Data("swiftty: \(error)\n".utf8))
  exit(64)
}
// Query before replacing the bundle: another copy or a command-line process
// with the same executable name must not suppress opening this installation.
if arguments.dropFirst().first == "--running-app" {
  guard arguments.count == 3 else {
    FileHandle.standardError.write(
      Data("usage: swiftty --running-app APP_PATH\n".utf8)
    )
    exit(64)
  }
  let requested = URL(fileURLWithPath: arguments[2]).standardizedFileURL
    .resolvingSymlinksInPath().path
  let running = NSWorkspace.shared.runningApplications.contains { application in
    application.processIdentifier != ProcessInfo.processInfo.processIdentifier
      && !application.isTerminated
      && application.bundleURL?.standardizedFileURL.resolvingSymlinksInPath()
        .path == requested
  }
  print(running ? "running" : "stopped")
  exit(0)
}
if arguments.dropFirst().first == "--configure-roaming" {
  exit(RoamingSetupCommand.run(Array(arguments.dropFirst(2))))
}
if arguments.dropFirst().first == "--durable-sessions" {
  let done = DispatchSemaphore(value: 0)
  let status = Mutex<Int32>(0)
  let rest = Array(arguments.dropFirst(2))
  Task.detached {
    let value = await DurableSessions.command(rest)
    status.withLock { $0 = value }
    done.signal()
  }
  done.wait()
  exit(status.withLock { $0 })
}
let app = NSApplication.shared
// The durable gateway is the only SwiftMux topology; `--gateway-service`
// selects another installation (tests, qualification fixtures).
@MainActor
func gatewayApplication(service: String) -> MuxGatewayApplication {
  MuxGatewayApplication(connect: {
    try await MuxGatewayConnection.connect(
      peerRequirement: GuardianPeerSigningPolicy.requirementForCurrentProcess(),
      channel: { .connect(machService: service, queue: $0) }
    )
  })
}
let delegate = AppDelegate(
  gatewayApplication: gatewayApplication(
    service: gatewayService ?? DurableSessions.gatewayControl
  )
)
app.delegate = delegate
app.setActivationPolicy(.regular)
if gatewayService == nil {
  Task { @MainActor in
    guard let notice = await DurableSessions.startupNotice() else { return }
    let alert = NSAlert()
    alert.messageText = String(localized: "SwiftMux Sessions")
    alert.informativeText = notice
    alert.runModal()
  }
}
app.run()
