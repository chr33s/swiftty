import Darwin
import Foundation
@testable import Swiftty
import Security
import Synchronization
import Testing

@MainActor
struct MuxUpdateBundleTests {
  @Test
  func metadataTraversalOnlyRequiresSearchPermissionOnAncestors() throws {
    try #require(geteuid() != 0, "directory permissions must be enforced")
    let fixture = try Fixture()
    defer {
      _ = chmod(fixture.root.path, 0o700)
      try? FileManager.default.removeItem(at: fixture.root)
    }
    try #require(chmod(fixture.root.path, 0o111) == 0)
    // The metadata is readable even though its ancestor cannot be listed.
    let metadata = fixture.current.appendingPathComponent("Contents/Info.plist")
    #expect(!(try Data(contentsOf: metadata)).isEmpty)
    let directory = Darwin.open(fixture.root.path, O_RDONLY | O_DIRECTORY)
    if directory >= 0 { _ = Darwin.close(directory) }
    try #require(directory == -1 && errno == EACCES)
    try MuxUpdateBundle.validate(fixture.candidate, replacing: fixture.current)
  }

  @Test(arguments: [false, true])
  func containedMetadataLinksRemainValid(_ directory: Bool) throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let link =
      directory
      ? fixture.helperFile.deletingLastPathComponent() : fixture.helperFile
    let target = link.deletingLastPathComponent()
      .appendingPathComponent("InternalMetadata")
    try FileManager.default.moveItem(at: link, to: target)
    try FileManager.default.createSymbolicLink(
      at: link,
      withDestinationURL: target
    )
    try MuxUpdateBundle.validate(fixture.candidate, replacing: fixture.current)
  }

  @Test
  func metadataParentReplacementCannotEscapeItsBundle() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let metadata = fixture.helperFile
    let external = fixture.root.appendingPathComponent("ExternalAgents")
    try FileManager.default.createDirectory(
      at: external,
      withIntermediateDirectories: true
    )
    try FileManager.default.copyItem(
      at: metadata,
      to: external.appendingPathComponent(metadata.lastPathComponent)
    )
    let swapped = Mutex(false)
    #expect(throws: (any Error).self) {
      try MuxUpdateBundle.validate(
        fixture.candidate,
        replacing: fixture.current,
        beforeMetadataOpenForTesting: { file in
          guard file == metadata else { return }
          let parent = file.deletingLastPathComponent()
          try FileManager.default.removeItem(at: parent)
          try FileManager.default.createSymbolicLink(
            at: parent,
            withDestinationURL: external
          )
          swapped.withLock { $0 = true }
        }
      )
    }
    #expect(swapped.withLock { $0 })
  }

  @Test(arguments: [false, true])
  func metadataReplacementCannotBlockOrEscapeItsBundle(
    _ fifo: Bool
  ) async throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let candidate = fixture.candidate
    let current = fixture.current
    let metadata = fixture.helperFile
    let external = fixture.root.appendingPathComponent("External.plist")
    try FileManager.default.copyItem(at: metadata, to: external)
    let swapped = Mutex(false)
    let finished = Mutex(false)
    let validation = Task.detached {
      defer { finished.withLock { $0 = true } }
      do {
        try MuxUpdateBundle.validate(
          candidate,
          replacing: current,
          beforeMetadataOpenForTesting: { file in
            guard file == metadata else { return }
            try FileManager.default.removeItem(at: file)
            if fifo {
              guard mkfifo(file.path, 0o600) == 0 else {
                throw POSIXError(.EIO)
              }
            } else {
              try FileManager.default.createSymbolicLink(
                at: file,
                withDestinationURL: external
              )
            }
            swapped.withLock { $0 = true }
          }
        )
        return false
      } catch { return true }
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while !swapped.withLock({ $0 }), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(swapped.withLock { $0 })
    while !finished.withLock({ $0 }), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(
      finished.withLock { $0 },
      "metadata validation must finish before any FIFO writer appears"
    )
    // Release a blocked old implementation without leaving a hung worker.
    if fifo, !finished.withLock({ $0 }) {
      let writer = Darwin.open(metadata.path, O_WRONLY | O_NONBLOCK)
      try #require(writer >= 0)
      _ = Darwin.close(writer)
    }
    #expect(await validation.value)
  }

  @Test(arguments: [false, true], ["", "/.", "/./.", "/.."])
  func bundleRootsRejectSymbolicLinksBeforeReplacement(
    _ candidateLink: Bool,
    _ suffix: String
  ) throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let link = fixture.root.appendingPathComponent("Alias.app")
    try FileManager.default.createSymbolicLink(
      at: link,
      withDestinationURL: candidateLink ? fixture.candidate : fixture.current
    )
    let supplied = URL(fileURLWithPath: link.path + suffix)
    #expect(throws: MuxUpdateBundle.Invalid.self) {
      try MuxUpdateBundle.validate(
        candidateLink ? supplied : fixture.candidate,
        replacing: candidateLink ? fixture.current : supplied
      )
    }
    try MuxUpdateBundle.validate(fixture.candidate, replacing: fixture.current)
  }

  @Test(arguments: [
    "identifier", "executable", "helper", "launcher", "client", "shell",
    "plist", "same", "nested", "oversized", "metadataLink",
  ])
  func rejectsInvalidOrOverlappingCandidates(_ fault: String) throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    var source = fixture.candidate
    switch fault {
    case "identifier": try fixture.info("another.app", at: source)
    case "helper":
      try FileManager.default.removeItem(
        at: source.appendingPathComponent(
          "Contents/Library/Helpers/Worker.app/Contents/Info.plist"
        )
      )
    case "executable", "launcher", "client", "shell":
      let name =
        switch fault {
        case "launcher": "swmux-launcher"
        case "client": "swmux"
        case "shell": "swsh"
        default: "swiftty"
        }
      try FileManager.default.removeItem(
        at: source.appendingPathComponent("Contents/MacOS/\(name)")
      )
    case "plist": try Data("invalid".utf8).write(to: fixture.helperFile)
    case "metadataLink":
      let outside = fixture.root.appendingPathComponent("ExternalAgents")
      try FileManager.default.createDirectory(
        at: outside,
        withIntermediateDirectories: true
      )
      let bytes = try Data(contentsOf: fixture.helperFile)
      try bytes.write(to: outside.appendingPathComponent("Info.plist"))
      let folder = fixture.helperFile.deletingLastPathComponent()
      try FileManager.default.removeItem(at: folder)
      try FileManager.default.createSymbolicLink(
        at: folder,
        withDestinationURL: outside
      )
    case "same": source = fixture.current
    case "nested": source = fixture.current.appendingPathComponent("Nested.app")
    default:
      try Data(repeating: 0, count: 256 * 1024 + 1)
        .write(to: source.appendingPathComponent("Contents/Info.plist"))
    }
    #expect(throws: (any Error).self) {
      try MuxUpdateBundle.validate(source, replacing: fixture.current)
    }
  }

  @Test
  func signatureRequirementPinsIdentifierAndTeam() throws {
    let text = try MuxUpdateBundle.requirement(
      identifier: "dev.swiftty.app",
      team: "ABCDE12345"
    )
    #expect(text.contains(#"identifier "dev.swiftty.app""#))
    #expect(text.contains(#"leaf[subject.OU] = "ABCDE12345""#))
    #expect(text.contains("anchor apple generic"))
    var rule: SecRequirement?
    #expect(
      SecRequirementCreateWithString(text as CFString, [], &rule)
        == errSecSuccess
    )
  }

  @Test(arguments: [
    ("dev.swiftty.app\" or anchor apple", "ABCDE12345"), ("", "ABCDE12345"),
    ("dev.swiftty.app", "abcde12345"), ("dev.swiftty.app", "ABCDE1234"),
    ("dev.swiftty.app", "ABCDE12345\" or true"),
  ])
  func signatureRequirementRejectsUnsafeValues(identifier: String, team: String)
  {
    #expect(throws: MuxUpdateBundle.Invalid.self) {
      try MuxUpdateBundle.requirement(identifier: identifier, team: team)
    }
  }

  @Test
  func unsignedCandidateFailsSignatureValidation() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    // Structurally valid, but carries no signature at all.
    try MuxUpdateBundle.validate(fixture.candidate, replacing: fixture.current)
    #expect(throws: MuxUpdateBundle.Invalid.self) {
      try MuxUpdateBundle.validateSignature(
        fixture.candidate,
        signer: .init(identifier: "dev.swiftty.test", team: "ABCDE12345")
      )
    }
  }

  @Test
  func otherDevelopersSignatureFailsValidation() throws {
    // Validly signed, but by Apple rather than the pinned Developer ID team.
    let app = URL(fileURLWithPath: "/System/Applications/Calculator.app")
    try #require(FileManager.default.fileExists(atPath: app.path))
    #expect(throws: MuxUpdateBundle.Invalid.self) {
      try MuxUpdateBundle.validateSignature(
        app,
        signer: .init(identifier: "com.apple.calculator", team: "ABCDE12345")
      )
    }
  }

  private struct Fixture {
    let root: URL
    let current: URL
    let candidate: URL
    /// The gateway helper's metadata, one of the files validation opens.
    var helperFile: URL {
      candidate.appendingPathComponent(
        "Contents/Library/Helpers/SwiftMuxGateway.app/Contents/Info.plist"
      )
    }

    init() throws {
      root = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString
      )
      current = root.appendingPathComponent("Current.app")
      candidate = root.appendingPathComponent("New.app")
      for bundle in [current, candidate] {
        try FileManager.default.createDirectory(
          at: bundle.appendingPathComponent("Contents/MacOS"),
          withIntermediateDirectories: true
        )
        try info("com.chr33s.swiftty", at: bundle)
      }
      for name in ["swiftty", "swmux-launcher", "swmux", "swsh"] {
        let file = candidate.appendingPathComponent("Contents/MacOS/\(name)")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: file)
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o755],
          ofItemAtPath: file.path
        )
      }
      for (bundle, executable) in MuxUpdateBundle.helpers {
        let contents = candidate.appendingPathComponent(
          "Contents/Library/Helpers/\(bundle)/Contents"
        )
        try FileManager.default.createDirectory(
          at: contents,
          withIntermediateDirectories: true
        )
        let helper = [
          "CFBundleIdentifier": "com.chr33s.swiftty.\(executable)",
          "CFBundleExecutable": executable,
        ]
        try PropertyListSerialization.data(
          fromPropertyList: helper,
          format: .xml,
          options: 0
        )
        .write(to: contents.appendingPathComponent("Info.plist"))
      }
    }

    func info(_ identifier: String, at bundle: URL) throws {
      let value = [
        "CFBundleIdentifier": identifier, "CFBundleExecutable": "swiftty",
        "CFBundlePackageType": "APPL",
      ]
      try PropertyListSerialization.data(
        fromPropertyList: value,
        format: .xml,
        options: 0
      )
      .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
    }
  }
}
