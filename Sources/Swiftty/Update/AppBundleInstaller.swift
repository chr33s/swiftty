import Darwin
import Foundation
import SwiftMuxClient

/// Installs a verified app over the running one when SwiftMux runs as the
/// durable topology (spec.durability.md §5.2): sessions live in helpers
/// outside the app bundle, so the bundle can be swapped while they keep
/// running. The new app's `--durable-sessions update` then replaces the
/// gateway; if that does not complete, the swap is reversed. Mirrors
/// Scripts/install.sh and Scripts/install-app.py.
struct AppBundleInstaller: Sendable {
  /// The installed app, e.g. /Applications/Swiftty.app.
  let current: URL
  /// Checks the copy about to be swapped in. The download was verified when
  /// it was prepared, but it may have waited in Caches since then.
  var validate: @Sendable (_ app: URL) throws -> Void
  /// Runs the new app's `swiftty --durable-sessions update`; throws unless
  /// the gateway was updated.
  var updateDurableSessions: @Sendable (_ app: URL) async throws -> Void =
    AppBundleInstaller.runDurableUpdate

  static let workPrefix = ".Swiftty-update-"

  init(current: URL) {
    self.current = current
    validate = { app in
      try MuxUpdateBundle.validate(app, replacing: current)
      try MuxUpdateBundle.validateSignature(app, notarized: true)
    }
  }

  /// Copies `staged` next to `current`, checks the copy, atomically swaps
  /// the two, then updates the durable helpers from the new app. On return
  /// the new app is installed; the caller relaunches.
  func install(_ staged: URL) async throws {
    let manager = FileManager.default
    let parent = current.deletingLastPathComponent()
    guard manager.isWritableFile(atPath: parent.path) else {
      throw UpdateError(
        "Swiftty cannot write to \(parent.path). Install the update manually."
      )
    }
    removeAbandonedWork(in: parent)
    let work = try Self.makeWorkDirectory(in: parent)
    defer { try? manager.removeItem(at: work) }
    let copy = work.appendingPathComponent(current.lastPathComponent)
    try await UpdateDownloader.run("/usr/bin/ditto", [staged.path, copy.path])
    // The copy is what runs; check it, not the cached original.
    try validate(copy)
    try Self.swap(copy, current)
    // `copy` now holds the previous app.
    do { try await updateDurableSessions(current) } catch {
      do { try Self.swap(copy, current) } catch {
        throw UpdateError(
          "The update failed and the previous app could not be restored: \(error)"
        )
      }
      throw error
    }
  }

  /// A private directory beside the app, so the swap is a rename within
  /// one directory.
  static func makeWorkDirectory(in parent: URL) throws -> URL {
    var template = Array(
      parent.appendingPathComponent("\(workPrefix)XXXXXX").path.utf8CString
    )
    let created = template.withUnsafeMutableBufferPointer {
      mkdtemp($0.baseAddress!) != nil
    }
    guard created else {
      throw UpdateError(
        "Could not prepare the update: \(String(cString: strerror(errno)))."
      )
    }
    // mkdtemp filled in the template in place.
    let path = String(
      decoding: template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
      as: UTF8.self
    )
    return URL(fileURLWithPath: path, isDirectory: true)
  }

  /// Work directories an interrupted install left behind (each may hold a
  /// whole app). Only one install runs at a time.
  private func removeAbandonedWork(in parent: URL) {
    let entries =
      (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
    for name in entries where name.hasPrefix(Self.workPrefix) {
      try? FileManager.default.removeItem(
        at: parent.appendingPathComponent(name)
      )
    }
  }

  /// Exchanges two directory entries in one syscall; on failure neither
  /// name changes.
  static func swap(_ a: URL, _ b: URL) throws {
    guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else {
      throw UpdateError(
        "Could not replace the app: \(String(cString: strerror(errno)))."
      )
    }
  }

  static func runDurableUpdate(_ app: URL) async throws {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swiftty-durable-update-\(UUID().uuidString).log"
    )
    guard FileManager.default.createFile(atPath: log.path, contents: nil) else {
      throw UpdateError("Could not prepare the helper update.")
    }
    defer { try? FileManager.default.removeItem(at: log) }
    let output = try FileHandle(forWritingTo: log)
    defer { try? output.close() }
    let status = try await ProcessStatus.run(
      app.appendingPathComponent("Contents/MacOS/swiftty"),
      ["--durable-sessions", "update"],
      output: output
    )
    // Exits non-zero unless the gateway was updated (deferred and rolled
    // back included; DurableSessions.command).
    guard status != 0 else { return }
    let text = String(
      decoding: (try? Data(contentsOf: log))?.prefix(4096) ?? Data(),
      as: UTF8.self
    )
    .trimmingCharacters(in: .whitespacesAndNewlines)
    throw UpdateError(
      "SwiftMux helpers were not updated\(text.isEmpty ? "" : ": \(text)")."
    )
  }

  /// Starts `app` once this process has exited.
  static func relaunch(_ app: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c",
      "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$2\"",
      "swiftty-relaunch", String(getpid()), app.path,
    ]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
  }
}
