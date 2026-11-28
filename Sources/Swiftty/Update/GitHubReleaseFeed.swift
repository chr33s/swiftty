import Foundation
import SwifttyConfig

/// Release selection from the GitHub Releases API (docs/specs/apple.md §U.4).
/// Pure: no I/O, so every rule is unit-tested from fixture JSON.
enum GitHubReleaseFeed {
  static let repository = "chr33s/swiftty"
  static let api = "https://api.github.com/repos/\(repository)/releases"

  /// Stable: GitHub's latest published release, found however many
  /// prereleases followed it. Preview: the newest page of all releases.
  static func url(for channel: UpdatesConfig.Channel) -> URL {
    switch channel {
    case .stable: URL(string: "\(api)/latest")!
    case .preview: URL(string: "\(api)?per_page=20")!
    }
  }
  /// The release listing is bounded; anything larger is not a release feed.
  static let maximumFeedBytes = 2 * 1024 * 1024
  static let maximumArchiveBytes = 512 * 1024 * 1024
  static let maximumChecksumBytes = 1024

  struct Release: Decodable, Sendable {
    let tagName: String
    let name: String?
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let htmlURL: URL
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
      case tagName = "tag_name"
      case name, body, draft, prerelease
      case htmlURL = "html_url"
      case assets
    }
  }

  struct Asset: Decodable, Equatable, Sendable {
    let name: String
    let size: Int
    let browserDownloadURL: URL

    enum CodingKeys: String, CodingKey {
      case name, size
      case browserDownloadURL = "browser_download_url"
    }
  }

  /// A release this app can install.
  struct Candidate: Equatable, Sendable {
    let version: AppVersion
    let title: String
    let notes: String
    let page: URL
    let prerelease: Bool
    let archive: Asset
    let checksum: Asset
  }

  /// `/releases/latest` is one release; the listing is an array.
  static func decode(
    _ data: Data,
    channel: UpdatesConfig.Channel = .preview
  ) throws -> [Release] {
    switch channel {
    case .stable: [try JSONDecoder().decode(Release.self, from: data)]
    case .preview: try JSONDecoder().decode([Release].self, from: data)
    }
  }

  /// The newest installable release strictly newer than `current`, or nil.
  static func select(
    _ releases: [Release],
    current: AppVersion,
    channel: UpdatesConfig.Channel
  ) -> Candidate? {
    releases.lazy
      .filter { !$0.draft && (channel == .preview || !$0.prerelease) }
      .compactMap(candidate).filter { $0.version > current }
      .max { $0.version < $1.version }
  }

  /// Whether a prepared download survives a check: only while it is still
  /// the release `select` chooses. A newer one supersedes it; an older one
  /// or none means it was pulled (stable reads `/releases/latest`, so a
  /// deleted or demoted release is no longer chosen).
  static func keepsPrepared(_ prepared: AppVersion, newest: Candidate?) -> Bool
  { newest?.version == prepared }

  /// A release with exactly one well-formed macOS archive and its checksum
  /// on GitHub's download host; anything else is skipped, not guessed at.
  static func candidate(_ release: Release) -> Candidate? {
    let archives = release.assets.filter { archiveVersion($0.name) != nil }
    guard archives.count == 1, let archive = archives.first,
      let version = archiveVersion(archive.name), archive.size > 0,
      archive.size <= maximumArchiveBytes,
      isTrustedDownload(archive.browserDownloadURL)
    else { return nil }
    let checksums = release.assets.filter {
      $0.name == archive.name + ".sha256"
    }
    guard checksums.count == 1, let checksum = checksums.first,
      checksum.size > 0, checksum.size <= maximumChecksumBytes,
      isTrustedDownload(checksum.browserDownloadURL)
    else { return nil }
    let title = release.name.flatMap { $0.isEmpty ? nil : $0 }
    return Candidate(
      version: version,
      title: title ?? "Swiftty \(version)",
      notes: release.body ?? "",
      page: release.htmlURL,
      prerelease: release.prerelease,
      archive: archive,
      checksum: checksum
    )
  }

  /// `<Name>-<version>-<build>-macOS.zip`, as Scripts/release-mac-github.sh
  /// names it. The build comes from the asset because `vX.Y` tags carry none.
  static func archiveVersion(_ name: String) -> AppVersion? {
    guard name.hasSuffix("-macOS.zip"),
      name.utf8.allSatisfy({ byte in
        switch byte {
        case UInt8(ascii: "A") ... UInt8(ascii: "Z"),
          UInt8(ascii: "a") ... UInt8(ascii: "z"),
          UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "."),
          UInt8(ascii: "_"), UInt8(ascii: "-"):
          true
        default: false
        }
      })
    else { return nil }
    let parts = name.dropLast("-macOS.zip".count)
      .split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count >= 3, !parts[0].isEmpty else { return nil }
    return AppVersion(
      short: String(parts[parts.count - 2]),
      build: String(parts[parts.count - 1])
    )
  }

  /// Release downloads start on github.com and redirect to GitHub's asset
  /// hosts; nothing else is followed (docs/specs/apple.md §U.4).
  static let trustedHosts: Set<String> = [
    "github.com", "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
  ]

  static func isTrustedDownload(_ url: URL) -> Bool {
    url.scheme == "https" && url.user == nil && url.password == nil
      && url.port == nil && trustedHosts.contains(url.host?.lowercased() ?? "")
  }
}

/// `CFBundleShortVersionString` (dotted numbers) then `CFBundleVersion`
/// (a number), compared in that order.
struct AppVersion: Comparable, Sendable, CustomStringConvertible {
  let components: [Int]
  let build: UInt64
  let short: String

  init?(short: String, build: String) {
    func number(_ text: Substring) -> Int? {
      guard !text.isEmpty, text.count <= 9,
        text.allSatisfy({ $0.isASCII && $0.isNumber })
      else { return nil }
      return Int(text)
    }
    let parts = short.split(separator: ".", omittingEmptySubsequences: false)
    let components = parts.compactMap(number)
    guard !parts.isEmpty, parts.count <= 4, components.count == parts.count,
      !build.isEmpty, build.count <= 19,
      build.allSatisfy({ $0.isASCII && $0.isNumber }),
      let number = UInt64(build)
    else { return nil }
    self.components = components
    self.build = number
    self.short = short
  }

  init?(bundle: [String: Any]) {
    guard let short = bundle["CFBundleShortVersionString"] as? String,
      let build = bundle["CFBundleVersion"] as? String
    else { return nil }
    self.init(short: short, build: build)
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    let count = max(lhs.components.count, rhs.components.count)
    for i in 0 ..< count {
      let l = i < lhs.components.count ? lhs.components[i] : 0
      let r = i < rhs.components.count ? rhs.components[i] : 0
      if l != r { return l < r }
    }
    return lhs.build < rhs.build
  }

  static func == (lhs: Self, rhs: Self) -> Bool { !(lhs < rhs) && !(rhs < lhs) }

  var description: String { "\(short) (\(build))" }
}
