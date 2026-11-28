import CryptoKit
import Foundation
import SwiftMuxClient
import Synchronization

struct UpdateError: Error, CustomStringConvertible, Equatable {
  let description: String
  /// The release itself failed verification (checksum, contents, version
  /// or signature), as opposed to a transient download problem.
  let rejected: Bool
  init(_ description: String, rejected: Bool = false) {
    self.description = description
    self.rejected = rejected
  }
}

/// Network access for updates. Injected so tests run without the network.
struct UpdateTransport: Sendable {
  /// A GET whose body is at most `limit` bytes.
  var fetch:
    @Sendable (_ request: URLRequest, _ limit: Int) async throws -> (
      Data, HTTPURLResponse
    )
  /// Downloads `url` (at most `limit` bytes) to `destination`, which must
  /// not exist yet.
  var download:
    @Sendable (_ url: URL, _ limit: Int, _ destination: URL) async throws ->
      Void
}

extension UpdateTransport {
  /// Interactive requests (Check for Updates…).
  static let live = make(background: false)
  /// Unattended downloads: never over expensive (cellular, hotspot) or
  /// Low Data Mode networks.
  static let background = make(background: true)

  /// Ephemeral URLSession (no cookies or credentials). Redirects are followed
  /// only to GitHub's API and release-asset hosts over HTTPS.
  private static func make(background: Bool) -> UpdateTransport {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.allowsExpensiveNetworkAccess = !background
    configuration.allowsConstrainedNetworkAccess = !background
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = 60
    configuration.timeoutIntervalForResource = 30 * 60
    configuration.httpAdditionalHeaders = ["User-Agent": "Swiftty-Updater"]
    let session = URLSession(configuration: configuration)
    return UpdateTransport(
      fetch: { request, limit in
        try await boundedFetch(request, limit: limit, session: session)
      },
      download: { url, limit, destination in
        let guardDelegate = TransferGuard(limit: limit)
        let (file, response) = try await session.download(
          from: url,
          delegate: guardDelegate
        )
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
          let final = http.url, GitHubReleaseFeed.isTrustedDownload(final)
        else { throw UpdateError("The update could not be downloaded.") }
        let size =
          try FileManager.default.attributesOfItem(atPath: file.path)[.size]
          as? Int ?? .max
        guard size <= limit else {
          throw UpdateError("The downloaded update is too large.")
        }
        try FileManager.default.moveItem(at: file, to: destination)
      }
    )
  }
}

extension UpdateTransport {
  /// A GET of at most `limit` bytes, collected chunk by chunk as the
  /// session delivers them. A declared length over the limit is refused
  /// before the body; an undeclared one is cancelled once it passes it.
  static func boundedFetch(
    _ request: URLRequest,
    limit: Int,
    session: URLSession
  ) async throws -> (Data, HTTPURLResponse) {
    let collector = BoundedFetch(limit: limit)
    let task = session.dataTask(with: request)
    task.delegate = collector
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        collector.start(continuation)
        task.resume()
      }
    } onCancel: {
      task.cancel()
    }
  }
}

/// Redirects only to GitHub's API and release-asset hosts over HTTPS.
private func trustedRedirect(_ request: URLRequest) -> URLRequest? {
  guard let url = request.url,
    GitHubReleaseFeed.isTrustedDownload(url)
      || (url.scheme == "https" && url.host == "api.github.com")
  else { return nil }
  return request
}

/// Per-task delegate for `boundedFetch`: restricts redirects and collects
/// the body, cancelling it once it passes the limit.
private final class BoundedFetch: NSObject, URLSessionDataDelegate, Sendable {
  typealias Continuation = CheckedContinuation<
    (Data, HTTPURLResponse), any Error
  >
  private struct State {
    var continuation: Continuation?
    var response: HTTPURLResponse?
    var data = Data()
    var failure: UpdateError?
  }
  let limit: Int
  private let state = Mutex(State())
  init(limit: Int) { self.limit = limit }

  func start(_ continuation: Continuation) {
    state.withLock { $0.continuation = continuation }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? { trustedRedirect(request) }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse
  ) async -> URLSession.ResponseDisposition {
    let limit = limit
    return state.withLock { state in
      guard let http = response as? HTTPURLResponse else {
        state.failure = UpdateError(
          "The update server sent an invalid response."
        )
        return .cancel
      }
      if http.expectedContentLength > Int64(limit) {
        state.failure = UpdateError(
          "The update server's response is too large."
        )
        return .cancel
      }
      state.response = http
      if http.expectedContentLength > 0 {
        state.data.reserveCapacity(Int(http.expectedContentLength))
      }
      return .allow
    }
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive data: Data
  ) {
    let limit = limit
    let oversized = state.withLock { state in
      guard state.failure == nil else { return false }
      guard state.data.count + data.count <= limit else {
        state.failure = UpdateError(
          "The update server's response is too large."
        )
        state.data = Data()
        return true
      }
      state.data.append(data)
      return false
    }
    if oversized { dataTask.cancel() }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: (any Error)?
  ) {
    let (continuation, result) = state.withLock {
      state -> (Continuation?, Result<(Data, HTTPURLResponse), any Error>) in
      let continuation = state.continuation
      state.continuation = nil
      if let failure = state.failure {
        return (continuation, .failure(failure))
      }
      if let error { return (continuation, .failure(error)) }
      guard let response = state.response else {
        let invalid = UpdateError("The update server sent an invalid response.")
        return (continuation, .failure(invalid))
      }
      return (continuation, .success((state.data, response)))
    }
    continuation?.resume(with: result)
  }
}

/// Per-task delegate: restricts redirects and stops oversized downloads.
private final class TransferGuard: NSObject, URLSessionDownloadDelegate,
  Sendable
{
  let limit: Int
  init(limit: Int) { self.limit = limit }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? { trustedRedirect(request) }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    if totalBytesWritten > Int64(limit)
      || totalBytesExpectedToWrite > Int64(limit)
    {
      downloadTask.cancel()
    }
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {}
}

/// Downloads, checks and unpacks one release into a private directory
/// (spec.updates.md §5). The result has passed `validate`, which is the
/// structural and Developer ID signature check against the installed app.
struct UpdateDownloader: Sendable {
  let transport: UpdateTransport
  /// `~/Library/Caches/<bundle id>/Updates` in the app.
  let root: URL
  let validate: @Sendable (URL) throws -> Void

  func prepare(_ candidate: GitHubReleaseFeed.Candidate) async throws -> URL {
    let manager = FileManager.default
    try manager.createDirectory(
      at: root,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let work = root.appendingPathComponent(
      "\(candidate.version.build)",
      isDirectory: true
    )
    if manager.fileExists(atPath: work.path) {
      try manager.removeItem(at: work)
    }
    try manager.createDirectory(
      at: work,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    do { return try await prepare(candidate, in: work) } catch {
      try? manager.removeItem(at: work)
      throw error
    }
  }

  private func prepare(
    _ candidate: GitHubReleaseFeed.Candidate,
    in work: URL
  ) async throws -> URL {
    try Task.checkCancellation()
    let checksumFile = work.appendingPathComponent("archive.sha256")
    try await transport.download(
      candidate.checksum.browserDownloadURL,
      GitHubReleaseFeed.maximumChecksumBytes,
      checksumFile
    )
    let expected = try Self.parseChecksum(
      Data(contentsOf: checksumFile),
      for: candidate.archive.name
    )
    try Task.checkCancellation()
    let archive = work.appendingPathComponent("archive.zip")
    try await transport.download(
      candidate.archive.browserDownloadURL,
      candidate.archive.size,
      archive
    )
    let size =
      try FileManager.default.attributesOfItem(atPath: archive.path)[.size]
      as? Int
    guard size == candidate.archive.size else {
      throw UpdateError("The downloaded update is incomplete.")
    }
    guard try Self.sha256(of: archive) == expected else {
      throw UpdateError(
        "The downloaded update does not match its checksum.",
        rejected: true
      )
    }
    try Task.checkCancellation()
    // Nothing is unpacked until every entry is known to stay in the app.
    try UpdateArchive.inspect(archive)
    // Fresh and private: `work` was just created empty (0700).
    let extracted = work.appendingPathComponent("extracted", isDirectory: true)
    try FileManager.default.createDirectory(
      at: extracted,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    try await Self.run(
      "/usr/bin/ditto",
      ["-x", "-k", archive.path, extracted.path]
    )
    try? FileManager.default.removeItem(at: archive)
    let app = try Self.singleApp(in: extracted)
    try UpdateArchive.checkExtracted(extracted, app: app)
    do { try validate(app) } catch {
      throw UpdateError(String(describing: error), rejected: true)
    }
    let info = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
      format: nil
    )
    guard let info = info as? [String: Any],
      let version = AppVersion(bundle: info), version == candidate.version,
      version.short == candidate.version.short
    else {
      throw UpdateError(
        "The downloaded app's version does not match the release.",
        rejected: true
      )
    }
    return app
  }

  /// `shasum -a 256` output: `<64 hex>  <name>`.
  static func parseChecksum(_ data: Data, for name: String) throws -> String {
    let text = String(decoding: data, as: UTF8.self)
    let fields = text.split(whereSeparator: \.isWhitespace)
    guard fields.count == 2, fields[0].count == 64,
      fields[0].allSatisfy(\.isHexDigit),
      fields[1] == name || fields[1] == "*" + name
    else {
      throw UpdateError(
        "The update's checksum file is invalid.",
        rejected: true
      )
    }
    return fields[0].lowercased()
  }

  static func sha256(of file: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// The archive must hold exactly one real `.app` directory.
  static func singleApp(in directory: URL) throws -> URL {
    let entries = try FileManager.default
      .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { !$0.lastPathComponent.hasPrefix("__MACOSX") }
    guard entries.count == 1, let app = entries.first,
      app.pathExtension == "app",
      try FileManager.default.attributesOfItem(atPath: app.path)[.type]
        as? FileAttributeType == .typeDirectory
    else {
      throw UpdateError(
        "The update archive does not contain a single app.",
        rejected: true
      )
    }
    return app
  }

  /// Apps a previous `prepare` left ready under `root`
  /// (`<build>/extracted/<name>.app`), with their versions.
  static func preparedApps(in root: URL) -> [(version: AppVersion, app: URL)] {
    let manager = FileManager.default
    let builds =
      (try? manager.contentsOfDirectory(
        at: root,
        includingPropertiesForKeys: nil
      )) ?? []
    return builds.compactMap { build in
      let extracted = build.appendingPathComponent("extracted")
      guard let app = try? singleApp(in: extracted),
        let data = try? Data(
          contentsOf: app.appendingPathComponent("Contents/Info.plist")
        ),
        let info = try? PropertyListSerialization.propertyList(
          from: data,
          format: nil
        ) as? [String: Any], let version = AppVersion(bundle: info)
      else { return nil }
      return (version, app)
    }
  }

  static func run(_ executable: String, _ arguments: [String]) async throws {
    let status = try await ProcessStatus.run(
      URL(fileURLWithPath: executable),
      arguments
    )
    guard status == 0 else {
      throw UpdateError("\(executable) failed with status \(status).")
    }
  }
}
