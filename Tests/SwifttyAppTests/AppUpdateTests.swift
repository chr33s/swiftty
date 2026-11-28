import Foundation
@testable import Swiftty
import SwifttyConfig
import SwifttyCore
import Testing

struct GitHubReleaseFeedTests {
  static func asset(
    _ name: String,
    size: Int = 100,
    host: String = "github.com"
  ) -> [String: Any] {
    [
      "name": name, "size": size,
      "browser_download_url":
        "https://\(host)/chr33s/swiftty/releases/download/t/\(name)",
    ]
  }

  static func release(
    tag: String,
    draft: Bool = false,
    prerelease: Bool = false,
    assets: [[String: Any]]
  ) -> [String: Any] {
    [
      "tag_name": tag, "name": "Swiftty \(tag)", "body": "notes",
      "draft": draft, "prerelease": prerelease,
      "html_url": "https://github.com/chr33s/swiftty/releases/tag/\(tag)",
      "assets": assets,
    ]
  }

  static func pair(_ version: String, _ build: Int) -> [[String: Any]] {
    let zip = "Swiftty-\(version)-\(build)-macOS.zip"
    return [asset(zip, size: 5000), asset(zip + ".sha256", size: 90)]
  }

  static func decode(
    _ releases: [[String: Any]]
  ) throws -> [GitHubReleaseFeed.Release] {
    try GitHubReleaseFeed.decode(
      JSONSerialization.data(withJSONObject: releases)
    )
  }

  static let current = AppVersion(short: "0.2", build: "10")!

  @Test
  func archiveNamesCarryVersionAndBuild() {
    let v = GitHubReleaseFeed.archiveVersion("Swiftty-0.3.1-42-macOS.zip")
    #expect(v?.short == "0.3.1")
    #expect(v?.build == 42)
    for bad in [
      "Swiftty-0.3-macOS.zip", "Swiftty-0.3-x-macOS.zip",
      "Swiftty-0.3-42-macOS.zip.sha256", "Swiftty-0..3-42-macOS.zip",
      "Swift ty-0.3-42-macOS.zip", "-0.3-42-macOS.zip",
    ] { #expect(GitHubReleaseFeed.archiveVersion(bad) == nil, "\(bad)") }
  }

  @Test
  func versionsCompareShortVersionThenBuild() {
    let v = { AppVersion(short: $0, build: $1)! }
    #expect(v("0.2", "99") < v("0.3", "1"))
    #expect(v("0.3", "1") < v("0.3", "2"))
    #expect(v("0.3", "5") == v("0.3.0", "5"))
    #expect(v("0.10", "1") > v("0.9", "1"))
    #expect(AppVersion(short: "1.a", build: "1") == nil)
    #expect(AppVersion(short: "1.0", build: "-1") == nil)
  }

  @Test
  func selectsNewestEligibleRelease() throws {
    let releases = try Self.decode([
      Self.release(tag: "v0.4", draft: true, assets: Self.pair("0.4", 40)),
      Self.release(
        tag: "mac-v0.3-31",
        prerelease: true,
        assets: Self.pair("0.3", 31)
      ), Self.release(tag: "v0.3", assets: Self.pair("0.3", 30)),
      Self.release(tag: "v0.2", assets: Self.pair("0.2", 10)),
    ])
    let stable = GitHubReleaseFeed.select(
      releases,
      current: Self.current,
      channel: .stable
    )
    #expect(stable?.version.build == 30)
    let preview = GitHubReleaseFeed.select(
      releases,
      current: Self.current,
      channel: .preview
    )
    #expect(preview?.version.build == 31)
    #expect(preview?.prerelease == true)
  }

  @Test
  func stableReadsTheLatestReleaseEndpoint() throws {
    #expect(
      GitHubReleaseFeed.url(for: .stable).absoluteString
        == "https://api.github.com/repos/chr33s/swiftty/releases/latest"
    )
    let latest = try JSONSerialization.data(
      withJSONObject: Self.release(tag: "v0.3", assets: Self.pair("0.3", 30))
    )
    let releases = try GitHubReleaseFeed.decode(latest, channel: .stable)
    #expect(
      GitHubReleaseFeed.select(
        releases,
        current: Self.current,
        channel: .stable
      )?
      .version.build == 30
    )
  }

  @Test
  func neverOffersTheSameOrOlderVersion() throws {
    let releases = try Self.decode([
      Self.release(tag: "v0.2", assets: Self.pair("0.2", 10)),
      Self.release(tag: "v0.1", assets: Self.pair("0.1", 99)),
    ])
    #expect(
      GitHubReleaseFeed.select(
        releases,
        current: Self.current,
        channel: .preview
      ) == nil
    )
  }

  @Test
  func preparedDownloadIsKeptOnlyWhileItIsTheNewestRelease() throws {
    let prepared = AppVersion(short: "1.4", build: "40")!
    func newest(
      _ releases: [[String: Any]]
    ) throws -> GitHubReleaseFeed.Candidate? {
      GitHubReleaseFeed.select(
        try Self.decode(releases),
        current: Self.current,
        channel: .stable
      )
    }
    let v140 = Self.release(tag: "v1.4", assets: Self.pair("1.4", 40))
    let v141 = Self.release(tag: "v1.4.1", assets: Self.pair("1.4.1", 41))
    let v139 = Self.release(tag: "v1.3.9", assets: Self.pair("1.3.9", 39))
    // Still the latest: kept.
    #expect(
      GitHubReleaseFeed.keepsPrepared(prepared, newest: try newest([v140]))
    )
    // Pulled and replaced by 1.4.1: superseded.
    let replacement = try newest([v141, v139])
    #expect(replacement?.version.short == "1.4.1")
    #expect(!GitHubReleaseFeed.keepsPrepared(prepared, newest: replacement))
    // Pulled, latest is older again: withdrawn even though 1.3.9 is newer
    // than the running app.
    #expect(
      !GitHubReleaseFeed.keepsPrepared(prepared, newest: try newest([v139]))
    )
    // No release newer than the running app at all.
    #expect(!GitHubReleaseFeed.keepsPrepared(prepared, newest: nil))
  }

  static var malformed: [[[String: Any]]] {
    [
      // No checksum.
      [asset("Swiftty-0.3-30-macOS.zip")],
      // Two archives.
      pair("0.3", 30) + [asset("Swiftty-0.3-31-macOS.zip")],
      // Archive on a foreign host.
      [
        asset("Swiftty-0.3-30-macOS.zip", host: "example.com"),
        asset("Swiftty-0.3-30-macOS.zip.sha256"),
      ],
      // Checksum on a foreign host.
      [
        asset("Swiftty-0.3-30-macOS.zip"),
        asset(
          "Swiftty-0.3-30-macOS.zip.sha256",
          host: "evil.github.com.example"
        ),
      ],
      // Oversized checksum.
      [
        asset("Swiftty-0.3-30-macOS.zip"),
        asset("Swiftty-0.3-30-macOS.zip.sha256", size: 5000),
      ],
    ]
  }

  @Test(arguments: 0 ..< 5)
  func skipsMalformedReleases(_ index: Int) throws {
    let releases = try Self.decode([
      Self.release(tag: "v0.3", assets: Self.malformed[index])
    ])
    #expect(
      GitHubReleaseFeed.select(
        releases,
        current: Self.current,
        channel: .stable
      ) == nil
    )
  }

  @Test
  func trustsOnlyGitHubDownloadHostsOverHTTPS() {
    let trusted = [
      "https://github.com/a", "https://objects.githubusercontent.com/a",
      "https://release-assets.githubusercontent.com/a",
    ]
    let untrusted = [
      "http://github.com/a", "https://github.com.example/a",
      "https://user@github.com/a", "https://github.com:8443/a",
      "https://api.github.com/a",
    ]
    for url in trusted {
      #expect(GitHubReleaseFeed.isTrustedDownload(URL(string: url)!))
    }
    for url in untrusted {
      #expect(!GitHubReleaseFeed.isTrustedDownload(URL(string: url)!))
    }
  }
}

struct UpdateDownloaderTests {
  /// A local release: a zipped fixture app plus its checksum, served by a
  /// transport that copies files instead of using the network.
  struct Release {
    let root: URL
    let candidate: GitHubReleaseFeed.Candidate
    let transport: UpdateTransport

    init(
      version: String = "0.3",
      build: String = "30",
      appVersion: String? = nil,
      apps: Int = 1,
      corruptChecksum: Bool = false,
      links: [(path: String, target: String)] = [],
      archive: Data? = nil
    ) throws {
      root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "swiftty-update-\(UUID().uuidString)"
      )
      let source = root.appendingPathComponent("source")
      let payload = root.appendingPathComponent("payload")
      try FileManager.default.createDirectory(
        at: payload,
        withIntermediateDirectories: true
      )
      for index in 0 ..< apps {
        let app = payload.appendingPathComponent(
          index == 0 ? "Swiftty.app" : "Other\(index).app"
        )
        try FileManager.default.createDirectory(
          at: app.appendingPathComponent("Contents"),
          withIntermediateDirectories: true
        )
        try PropertyListSerialization.data(
          fromPropertyList: [
            "CFBundleShortVersionString": appVersion ?? version,
            "CFBundleVersion": build,
          ],
          format: .xml,
          options: 0
        )
        .write(to: app.appendingPathComponent("Contents/Info.plist"))
      }
      for link in links {
        let path = payload.appendingPathComponent("Swiftty.app/\(link.path)")
        try FileManager.default.createDirectory(
          at: path.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
          atPath: path.path,
          withDestinationPath: link.target
        )
      }
      try FileManager.default.createDirectory(
        at: source,
        withIntermediateDirectories: true
      )
      let name = "Swiftty-\(version)-\(build)-macOS.zip"
      let zip = source.appendingPathComponent(name)
      let ditto = Process()
      ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      ditto.arguments = ["-c", "-k", payload.path, zip.path]
      try ditto.run()
      ditto.waitUntilExit()
      if let archive { try archive.write(to: zip) }
      var digest = try UpdateDownloader.sha256(of: zip)
      if corruptChecksum { digest = String(repeating: "0", count: 64) }
      try Data("\(digest)  \(name)\n".utf8)
        .write(to: source.appendingPathComponent(name + ".sha256"))
      let size =
        try FileManager.default.attributesOfItem(atPath: zip.path)[.size]
        as! Int
      let base = URL(
        string: "https://github.com/chr33s/swiftty/releases/download/t/"
      )!
      candidate = GitHubReleaseFeed.Candidate(
        version: AppVersion(short: version, build: build)!,
        title: "Swiftty \(version)",
        notes: "",
        page: base,
        prerelease: false,
        archive: .init(
          name: name,
          size: size,
          browserDownloadURL: base.appendingPathComponent(name)
        ),
        checksum: .init(
          name: name + ".sha256",
          size: 90,
          browserDownloadURL: base.appendingPathComponent(name + ".sha256")
        )
      )
      transport = UpdateTransport(
        fetch: { _, _ in throw UpdateError("unused") },
        download: { url, limit, destination in
          let file = source.appendingPathComponent(url.lastPathComponent)
          let size =
            try FileManager.default.attributesOfItem(atPath: file.path)[.size]
            as! Int
          guard size <= limit else { throw UpdateError("too large") }
          try FileManager.default.copyItem(at: file, to: destination)
        }
      )
    }

    func downloader(
      validate: @escaping @Sendable (URL) throws -> Void = { _ in }
    ) -> UpdateDownloader {
      UpdateDownloader(
        transport: transport,
        root: root.appendingPathComponent("cache"),
        validate: validate
      )
    }
  }

  @Test
  func preparesAVerifiedApp() async throws {
    let release = try Release()
    defer { try? FileManager.default.removeItem(at: release.root) }
    let app = try await release.downloader().prepare(release.candidate)
    #expect(app.lastPathComponent == "Swiftty.app")
    #expect(
      FileManager.default.fileExists(
        atPath: app.appendingPathComponent("Contents/Info.plist").path
      )
    )
  }

  @Test
  func checksumMismatchIsRejected() async throws {
    let release = try Release(corruptChecksum: true)
    defer { try? FileManager.default.removeItem(at: release.root) }
    await #expect(throws: UpdateError.self) {
      try await release.downloader().prepare(release.candidate)
    }
    // Nothing is left behind for a later install.
    let cache = release.root.appendingPathComponent("cache/30")
    #expect(!FileManager.default.fileExists(atPath: cache.path))
  }

  @Test
  func versionMismatchIsRejected() async throws {
    let release = try Release(appVersion: "0.1")
    defer { try? FileManager.default.removeItem(at: release.root) }
    await #expect(throws: UpdateError.self) {
      try await release.downloader().prepare(release.candidate)
    }
  }

  @Test
  func archiveWithSeveralAppsIsRejected() async throws {
    let release = try Release(apps: 2)
    defer { try? FileManager.default.removeItem(at: release.root) }
    await #expect(throws: UpdateError.self) {
      try await release.downloader().prepare(release.candidate)
    }
  }

  @Test
  func validationFailureStopsPreparation() async throws {
    let release = try Release()
    defer { try? FileManager.default.removeItem(at: release.root) }
    struct Untrusted: Error {}
    let error = await #expect(throws: UpdateError.self) {
      try await release.downloader(validate: { _ in throw Untrusted() })
        .prepare(release.candidate)
    }
    // A verification failure, so it is not downloaded again unattended.
    #expect(error?.rejected == true)
  }

  @Test
  func transientFailuresAreNotRejections() async throws {
    let release = try Release()
    defer { try? FileManager.default.removeItem(at: release.root) }
    let offline = UpdateDownloader(
      transport: UpdateTransport(
        fetch: { _, _ in throw UpdateError("unused") },
        download: { _, _, _ in throw UpdateError("offline") }
      ),
      root: release.root.appendingPathComponent("cache"),
      validate: { _ in }
    )
    let error = await #expect(throws: UpdateError.self) {
      try await offline.prepare(release.candidate)
    }
    #expect(error?.rejected == false)
  }

  @Test
  func preparedDownloadsAreFoundAfterRelaunch() async throws {
    let release = try Release()
    defer { try? FileManager.default.removeItem(at: release.root) }
    let downloader = release.downloader()
    let app = try await downloader.prepare(release.candidate)
    let prepared = UpdateDownloader.preparedApps(in: downloader.root)
    #expect(prepared.map(\.app) == [app])
    #expect(prepared.first?.version == release.candidate.version)
  }

  @Test
  func frameworkSymlinksInsideTheAppAreKept() async throws {
    let release = try Release(links: [
      ("Contents/Frameworks/X.framework/Versions/Current", "A"),
      ("Contents/Frameworks/X.framework/X", "Versions/Current/X"),
      ("Contents/Resources/bin/tool", "../../MacOS/tool"),
    ])
    defer { try? FileManager.default.removeItem(at: release.root) }
    let app = try await release.downloader().prepare(release.candidate)
    #expect(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: app.appendingPathComponent("Contents/Frameworks/X.framework/X")
          .path
      ) == "Versions/Current/X"
    )
    let extracted = app.deletingLastPathComponent()
    let mode =
      try
      FileManager.default.attributesOfItem(atPath: extracted.path)[
        .posixPermissions
      ] as? Int
    #expect(mode == 0o700)
  }

  @Test(arguments: ["/private/tmp", "../../..", "Contents/../..", "../../x"])
  func symlinksLeavingTheAppAreRejectedBeforeExtraction(
    _ target: String
  ) async throws {
    let release = try Release(links: [("Contents/escape", target)])
    defer { try? FileManager.default.removeItem(at: release.root) }
    let error = await #expect(throws: UpdateError.self) {
      try await release.downloader().prepare(release.candidate)
    }
    #expect(error?.rejected == true)
    #expect(
      !FileManager.default.fileExists(
        atPath: release.root.appendingPathComponent("cache/30").path
      )
    )
  }

  @Test
  func traversalArchiveIsNeverExtracted() async throws {
    let archive = TestZip.make([
      .init("Swiftty.app/Contents/Info.plist"), .init("../escaped"),
    ])
    let release = try Release(archive: archive)
    defer { try? FileManager.default.removeItem(at: release.root) }
    let extracted = UncheckedBox(false)
    let error = await #expect(throws: UpdateError.self) {
      try await release.downloader(validate: { _ in extracted.value = true })
        .prepare(release.candidate)
    }
    #expect(error?.rejected == true)
    #expect(!extracted.value)
    #expect(
      !FileManager.default.fileExists(
        atPath: release.root.appendingPathComponent("cache/escaped").path
      )
    )
  }

  static let hostileArchives: [(String, [TestZip.Entry])] = [
    ("parent", [.init("Swiftty.app/../../escaped")]),
    ("absolute", [.init("/tmp/Swiftty.app/x")]),
    ("dot", [.init("Swiftty.app/./x")]),
    ("backslash", [.init("Swiftty.app\\..\\x")]),
    ("outside the app", [.init("Swiftty.app/x"), .init("evil")]),
    ("two apps", [.init("Swiftty.app/x"), .init("Other.app/x")]),
    ("duplicate", [.init("Swiftty.app/x"), .init("Swiftty.app/X")]),
    (
      "absolute link",
      [.init("Swiftty.app/l", link: "/Users"), .init("Swiftty.app/x")]
    ), ("escaping link", [.init("Swiftty.app/Contents/l", link: "../..")]),
    ("dotdot after a name", [.init("Swiftty.app/l", link: "Contents/../..")]),
    ("link at the root", [.init("Swiftty.app", link: "/Applications")]),
    ("link in __MACOSX", [.init("__MACOSX/l", link: "x")]),
    ("AppleDouble link", [.init("._Swiftty.app", link: "/etc")]),
    (
      "entry through a link",
      [.init("Swiftty.app/l", link: "Contents"), .init("Swiftty.app/l/x")]
    ), ("fifo", [.init("Swiftty.app/p", mode: 0o010644)]),
    // ditto streams local headers: an entry missing from the central
    // directory, or named differently there, is still extracted.
    (
      "hidden entry",
      [.init("Swiftty.app/x"), .init("../hidden", hidden: true)]
    ),
    ("renamed entry", [.init("Swiftty.app/x", localName: "Swiftty.ap/../x")]),
  ]

  @Test(arguments: 0 ..< hostileArchives.count)
  func hostileArchivesAreRejected(_ index: Int) throws {
    let (label, entries) = Self.hostileArchives[index]
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swiftty-zip-\(UUID().uuidString).zip"
    )
    defer { try? FileManager.default.removeItem(at: file) }
    try TestZip.make(entries).write(to: file)
    let error = #expect(throws: UpdateError.self, "\(label)") {
      try UpdateArchive.inspect(file)
    }
    #expect(error?.rejected == true)
  }

  @Test
  func craftedArchiveWithInsideLinksIsAccepted() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swiftty-zip-\(UUID().uuidString).zip"
    )
    defer { try? FileManager.default.removeItem(at: file) }
    try TestZip.make([
      .init("Swiftty.app/", mode: 0o040755),
      .init("Swiftty.app/Contents/Info.plist"),
      .init("Swiftty.app/Contents/Current", link: "."),
      .init("Swiftty.app/Contents/Resources/l", link: "../Info.plist"),
      .init("__MACOSX/Swiftty.app/._x"), .init("._Swiftty.app"),
    ])
    .write(to: file)
    try UpdateArchive.inspect(file)
  }

  @Test
  func extractedSymlinksMustStayInTheApp() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swiftty-extracted-\(UUID().uuidString)"
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let app = root.appendingPathComponent("Swiftty.app")
    try FileManager.default.createDirectory(
      at: app.appendingPathComponent("Contents"),
      withIntermediateDirectories: true
    )
    let link = app.appendingPathComponent("Contents/l").path
    try FileManager.default.createSymbolicLink(
      atPath: link,
      withDestinationPath: "../Contents"
    )
    try UpdateArchive.checkExtracted(root, app: app)
    try FileManager.default.removeItem(atPath: link)
    try FileManager.default.createSymbolicLink(
      atPath: link,
      withDestinationPath: "/etc"
    )
    #expect(throws: UpdateError.self) {
      try UpdateArchive.checkExtracted(root, app: app)
    }
  }

  @Test
  func checksumFileMustNameTheArchive() throws {
    let digest = String(repeating: "a", count: 64)
    #expect(
      try UpdateDownloader.parseChecksum(
        Data("\(digest)  x.zip\n".utf8),
        for: "x.zip"
      ) == digest
    )
    #expect(throws: UpdateError.self) {
      try UpdateDownloader.parseChecksum(
        Data("\(digest)  y.zip\n".utf8),
        for: "x.zip"
      )
    }
    #expect(throws: UpdateError.self) {
      try UpdateDownloader.parseChecksum(
        Data("abc  x.zip\n".utf8),
        for: "x.zip"
      )
    }
  }
}

struct AppBundleInstallerTests {
  func makeApps() throws -> (root: URL, current: URL, staged: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swiftty-install-\(UUID().uuidString)"
    )
    let current = root.appendingPathComponent("Applications/Swiftty.app")
    let staged = root.appendingPathComponent("Staged/Swiftty.app")
    for (app, marker) in [(current, "old"), (staged, "new")] {
      try FileManager.default.createDirectory(
        at: app.appendingPathComponent("Contents"),
        withIntermediateDirectories: true
      )
      try Data(marker.utf8)
        .write(to: app.appendingPathComponent("Contents/marker"))
    }
    return (root, current, staged)
  }

  func marker(_ app: URL) throws -> String {
    String(
      decoding: try Data(
        contentsOf: app.appendingPathComponent("Contents/marker")
      ),
      as: UTF8.self
    )
  }

  @Test
  func installsAndUpdatesHelpersFromTheNewApp() async throws {
    let (root, current, staged) = try makeApps()
    defer { try? FileManager.default.removeItem(at: root) }
    let updated = UncheckedBox<String?>(nil)
    let validated = UncheckedBox<[URL]>([])
    var installer = AppBundleInstaller(current: current)
    installer.validate = { validated.value.append($0) }
    installer.updateDurableSessions = { app in
      updated.value = String(
        decoding: try Data(
          contentsOf: app.appendingPathComponent("Contents/marker")
        ),
        as: UTF8.self
      )
    }
    try await installer.install(staged)
    #expect(try marker(current) == "new")
    #expect(updated.value == "new")
    // The copy beside the app was checked, not the cached original.
    #expect(validated.value.count == 1)
    #expect(validated.value.first != staged)
    #expect(
      validated.value.first?.deletingLastPathComponent()
        .deletingLastPathComponent() == current.deletingLastPathComponent()
    )
    // The previous app and work directory are gone; the staged copy stays.
    let siblings = try FileManager.default.contentsOfDirectory(
      atPath: current.deletingLastPathComponent().path
    )
    #expect(siblings == ["Swiftty.app"])
    #expect(try marker(staged) == "new")
  }

  @Test
  func helperUpdateFailureRestoresThePreviousApp() async throws {
    let (root, current, staged) = try makeApps()
    defer { try? FileManager.default.removeItem(at: root) }
    var installer = AppBundleInstaller(current: current)
    installer.validate = { _ in }
    installer.updateDurableSessions = { _ in throw UpdateError("deferred") }
    await #expect(throws: UpdateError("deferred")) {
      try await installer.install(staged)
    }
    #expect(try marker(current) == "old")
    let siblings = try FileManager.default.contentsOfDirectory(
      atPath: current.deletingLastPathComponent().path
    )
    #expect(siblings == ["Swiftty.app"])
  }

  @Test
  func aCopyThatFailsVerificationIsNeverSwappedIn() async throws {
    let (root, current, staged) = try makeApps()
    defer { try? FileManager.default.removeItem(at: root) }
    struct Tampered: Error {}
    var installer = AppBundleInstaller(current: current)
    installer.validate = { _ in throw Tampered() }
    installer.updateDurableSessions = { _ in
      Issue.record("helpers updated from an unverified app")
    }
    await #expect(throws: Tampered.self) { try await installer.install(staged) }
    #expect(try marker(current) == "old")
    let siblings = try FileManager.default.contentsOfDirectory(
      atPath: current.deletingLastPathComponent().path
    )
    #expect(siblings == ["Swiftty.app"])
  }

  @Test
  func abandonedWorkDirectoriesAreRemoved() async throws {
    let (root, current, staged) = try makeApps()
    defer { try? FileManager.default.removeItem(at: root) }
    let parent = current.deletingLastPathComponent()
    let abandoned = try AppBundleInstaller.makeWorkDirectory(in: parent)
    #expect(
      abandoned.lastPathComponent.hasPrefix(AppBundleInstaller.workPrefix)
    )
    #expect(!abandoned.lastPathComponent.hasSuffix("XXXXXX"))
    try FileManager.default.createDirectory(
      at: abandoned.appendingPathComponent("Swiftty.app"),
      withIntermediateDirectories: true
    )
    var installer = AppBundleInstaller(current: current)
    installer.validate = { _ in }
    installer.updateDurableSessions = { _ in }
    try await installer.install(staged)
    let siblings = try FileManager.default.contentsOfDirectory(
      atPath: parent.path
    )
    #expect(siblings == ["Swiftty.app"])
  }
}

/// Writes stored zips byte by byte, so tests can build entries `zip` and
/// `ditto` refuse to: traversal names, links anywhere, and local headers
/// that disagree with the central directory.
enum TestZip {
  struct Entry {
    var name: String
    var contents: Data
    var mode: UInt32
    /// In the local headers only, as a streaming extractor sees it.
    var hidden: Bool
    var localName: String?

    init(
      _ name: String,
      link: String? = nil,
      mode: UInt32? = nil,
      hidden: Bool = false,
      localName: String? = nil
    ) {
      self.name = name
      contents = Data((link ?? "x").utf8)
      self.mode =
        mode
        ?? (link != nil ? 0o120777 : name.hasSuffix("/") ? 0o040755 : 0o100644)
      self.hidden = hidden
      self.localName = localName
    }
  }

  static func make(_ entries: [Entry]) -> Data {
    var out = Data()
    var central = Data()
    var count = 0
    func le(_ value: Int, _ bytes: Int, into data: inout Data) {
      for i in 0 ..< bytes {
        data.append(UInt8(truncatingIfNeeded: value >> (8 * i)))
      }
    }
    for entry in entries {
      let offset = out.count
      let name = Data(entry.name.utf8)
      let localName = Data((entry.localName ?? entry.name).utf8)
      let size = entry.contents.count
      le(0x0403_4b50, 4, into: &out)
      for (value, bytes) in [
        (20, 2), (0, 2), (0, 2), (0, 4), (0, 4), (size, 4), (size, 4),
      ] { le(value, bytes, into: &out) }
      le(localName.count, 2, into: &out)
      le(0, 2, into: &out)
      out.append(localName)
      out.append(entry.contents)
      if entry.hidden { continue }
      count += 1
      le(0x0201_4b50, 4, into: &central)
      for (value, bytes) in [
        (0x0314, 2), (20, 2), (0, 2), (0, 2), (0, 4), (0, 4), (size, 4),
        (size, 4), (name.count, 2), (0, 2), (0, 2), (0, 2), (0, 2),
        (Int(entry.mode) << 16, 4), (offset, 4),
      ] { le(value, bytes, into: &central) }
      central.append(name)
    }
    let directory = out.count
    out.append(central)
    le(0x0605_4b50, 4, into: &out)
    for (value, bytes) in [
      (0, 2), (0, 2), (count, 2), (count, 2), (central.count, 4),
      (directory, 4), (0, 2),
    ] { le(value, bytes, into: &out) }
    return out
  }
}

final class UncheckedBox<Value>: @unchecked Sendable {
  var value: Value
  init(_ value: Value) { self.value = value }
}

struct UpdatesConfigTests {
  @Test
  func defaultsAreOffAndStable() throws {
    let config = try ConfigLoader.decode("{}")
    #expect(config.updates == nil)
    #expect(
      UpdatesConfig.default
        == .init(check: false, install: false, channel: .stable)
    )
  }

  @Test
  func otherSettingsEditsDoNotWriteTheUpdatesKey() throws {
    let text = try ConfigurationEditor.editing("{}") { $0.copyOnSelect = true }
    #expect(!text.contains("updates"))
  }

  @Test
  func restoringTheDefaultsRemovesTheUpdatesKey() throws {
    var text = try ConfigurationEditor.editing("{}") {
      $0.updates = UpdatesConfig(check: true)
    }
    #expect(text.contains("updates"))
    text = try ConfigurationEditor.editing(text) { $0.updates?.check = false }
    #expect(!text.contains("updates"))
  }

  @Test
  func decodesAndRejectsUnknownKeys() throws {
    let config = try ConfigLoader.decode(
      #"{"updates": {"check": true, "install": true, "channel": "preview"}}"#
    )
    #expect(
      config.updates == .init(check: true, install: true, channel: .preview)
    )
    #expect(throws: (any Error).self) {
      try ConfigLoader.decode(#"{"updates": {"auto": true}}"#)
    }
    #expect(throws: (any Error).self) {
      try ConfigLoader.decode(#"{"updates": {"channel": "nightly"}}"#)
    }
  }

  @Test
  func settingsEditsRoundTrip() throws {
    var text = try ConfigurationEditor.editing("{}") {
      $0.updates = UpdatesConfig(check: true)
    }
    text = try ConfigurationEditor.editing(text) {
      $0.updates?.channel = .preview
    }
    let config = try ConfigLoader.decode(text)
    #expect(config.updates?.check == true)
    #expect(config.updates?.channel == .preview)
  }
}
