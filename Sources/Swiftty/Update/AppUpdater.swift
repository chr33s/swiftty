import AppKit
import Foundation
import SwifttyConfig
import UserNotifications

/// Check for Updates… and opt-in automatic updates from GitHub Releases
/// (spec.updates.md). Developer ID builds only: anything else (ad-hoc,
/// development, `swift run`) reports that it cannot update itself.
@MainActor
final class AppUpdater {
  /// A verified app waiting to be installed.
  struct Prepared: Equatable {
    let version: AppVersion
    let app: URL
  }

  enum State: Equatable {
    case idle
    /// A check is running; it carries the prepared download it started
    /// from, which it keeps, replaces or withdraws.
    case checking(Prepared?)
    /// An update or install dialog is open; background checks wait.
    case offering
    case downloading(AppVersion)
    case ready(Prepared)
    case installing
  }

  /// How a verified app is installed (AppDelegate: swap the app, hand the
  /// helpers to the gateway updater, relaunch; sessions keep running).
  struct Installation {
    /// Installs a verified app. Throws `CancellationError` when the user
    /// backed out of a step that already reported itself.
    var install: @MainActor (URL) async throws -> Void
  }

  private(set) var state: State = .idle { didSet { onChange() } }
  /// Called on every state change (menu title).
  var onChange: @MainActor () -> Void = {}
  var settings: UpdatesConfig {
    didSet { if settings != oldValue { reschedule() } }
  }

  private let current: AppVersion?
  private let currentBundle: URL
  private let transport: UpdateTransport
  /// Unattended downloads avoid expensive and Low Data Mode networks.
  private let backgroundTransport: UpdateTransport
  private let cache: URL
  private let defaults: UserDefaults
  private let installation: Installation
  private let unavailableReason: String?
  private var scheduler: NSBackgroundActivityScheduler?

  private enum Key {
    static func etag(_ channel: UpdatesConfig.Channel) -> String {
      "UpdateFeedETag.\(channel.rawValue)"
    }
    static let lastCheck = "UpdateLastCheck"
    static let skipped = "UpdateSkippedVersion"
    /// A version whose download failed verification: not downloaded again
    /// unattended (Check for Updates… still offers it).
    static let rejected = "UpdateRejectedVersion"
  }
  static let checkInterval: TimeInterval = 24 * 60 * 60
  private static let fourthButton = NSApplication.ModalResponse(
    rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1
  )

  init(
    settings: UpdatesConfig,
    installation: Installation,
    bundle: Bundle = .main,
    transport: UpdateTransport = .live,
    backgroundTransport: UpdateTransport = .background,
    defaults: UserDefaults = .standard
  ) {
    self.settings = settings
    self.installation = installation
    self.transport = transport
    self.backgroundTransport = backgroundTransport
    self.defaults = defaults
    currentBundle = bundle.bundleURL
    current = bundle.infoDictionary.flatMap(AppVersion.init(bundle:))
    let identifier = bundle.bundleIdentifier ?? "com.chr33s.swiftty"
    cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
      .first!
      .appendingPathComponent(identifier, isDirectory: true)
      .appendingPathComponent("Updates", isDirectory: true)
    if bundle.bundleURL.pathExtension != "app" || current == nil {
      unavailableReason = "This copy of Swiftty is not an installed app."
    } else {
      do {
        _ = try MuxUpdateBundle.runningSigner()
        unavailableReason = nil
      } catch { unavailableReason = String(describing: error) }
    }
  }

  var isAvailable: Bool { unavailableReason == nil }

  var menuTitle: String {
    switch state {
    case .idle, .offering: "Check for Updates…"
    case .checking: "Checking for Updates…"
    case let .downloading(version): "Downloading Swiftty \(version.short)…"
    case let .ready(prepared):
      "Install Swiftty \(prepared.version.short) and Relaunch…"
    case .installing: "Installing Update…"
    }
  }

  var menuEnabled: Bool {
    switch state {
    case .idle, .ready: true
    case .checking, .offering, .downloading, .installing: false
    }
  }

  /// Restores a download verified before the last quit, then starts the
  /// background schedule; call once at launch.
  func start() {
    restorePreparedDownload()
    reschedule()
  }

  /// The menu item: check, then install what is ready if it is still the
  /// newest release (it may have been replaced or withdrawn since).
  func menuAction() { check(userInitiated: true) }

  // MARK: Checking

  /// Runs while idle and while a download is ready: a release newer than
  /// the prepared one replaces it, and one the feed no longer selects is
  /// withdrawn (spec.updates.md §3).
  func check(userInitiated: Bool) {
    let prepared: Prepared?
    switch state {
    case .idle: prepared = nil
    case let .ready(ready): prepared = ready
    case .checking, .offering, .downloading, .installing: return
    }
    guard let current, unavailableReason == nil else {
      if userInitiated {
        NSAlert.show("Swiftty cannot update itself.", unavailableReason ?? "")
      }
      return
    }
    state = .checking(prepared)
    let channel = settings.channel
    Task {
      let releases: [GitHubReleaseFeed.Release]
      do { releases = try await fetchReleases(channel) } catch {
        // Only `restorePreparedDownload` changes a checking state.
        guard case let .checking(prepared) = state else { return }
        state = prepared.map(State.ready) ?? .idle
        if userInitiated, let prepared {
          // Offline: the verified download can still be installed.
          confirmInstall(prepared)
        } else if userInitiated {
          NSAlert.show(
            "Swiftty could not check for updates.",
            String(describing: error)
          )
        } else {
          NSLog("Swiftty update check: %@", String(describing: error))
        }
        return
      }
      defaults.set(Date(), forKey: Key.lastCheck)
      guard case let .checking(prepared) = state else { return }
      let candidate = GitHubReleaseFeed.select(
        releases,
        current: current,
        channel: channel
      )
      if let prepared {
        if GitHubReleaseFeed.keepsPrepared(prepared.version, newest: candidate)
        {
          state = .ready(prepared)
          if userInitiated { confirmInstall(prepared) }
          return
        }
        // Superseded or withdrawn: nothing is downloading or installing
        // while checking, so the stale download can go.
        removeDownloads(except: nil)
        NSLog(
          "Swiftty update: discarded %@, no longer the newest release",
          prepared.version.description
        )
      }
      state = .idle
      guard let candidate else {
        if userInitiated {
          let withdrawn =
            prepared.map {
              "Swiftty \($0.version.short) is no longer available and its download was removed. "
            } ?? ""
          NSAlert.show(
            "Swiftty is up to date.",
            withdrawn
              + "Version \(current) is the newest \(channel == .preview ? "preview" : "release")."
          )
        }
        return
      }
      if userInitiated {
        offer(candidate)
      } else if ![Key.skipped, Key.rejected]
        .contains(where: {
          defaults.string(forKey: $0) == candidate.version.description
        })
      {
        if settings.install {
          download(candidate, userInitiated: false)
        } else {
          notify(
            "Swiftty \(candidate.version.short) is available",
            "Choose Check for Updates… in the swiftty menu to install it."
          )
        }
      }
    }
  }

  /// Stable reads `/releases/latest`, which GitHub resolves over every
  /// release however many prereleases followed it; preview reads the
  /// newest page of all releases.
  private func fetchReleases(
    _ channel: UpdatesConfig.Channel
  ) async throws -> [GitHubReleaseFeed.Release] {
    var request = URLRequest(url: GitHubReleaseFeed.url(for: channel))
    request.setValue(
      "application/vnd.github+json",
      forHTTPHeaderField: "Accept"
    )
    request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    let cached = cache.appendingPathComponent("feed-\(channel.rawValue).json")
    let cachedData = try? Data(contentsOf: cached)
    if cachedData != nil, let etag = defaults.string(forKey: Key.etag(channel))
    {
      request.setValue(etag, forHTTPHeaderField: "If-None-Match")
    }
    let (data, response) = try await transport.fetch(
      request,
      GitHubReleaseFeed.maximumFeedBytes
    )
    switch response.statusCode {
    case 200:
      let releases = try GitHubReleaseFeed.decode(data, channel: channel)
      try? FileManager.default.createDirectory(
        at: cache,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
      if (try? data.write(to: cached, options: .atomic)) != nil,
        let etag = response.value(forHTTPHeaderField: "ETag")
      {
        defaults.set(etag, forKey: Key.etag(channel))
      } else {
        defaults.removeObject(forKey: Key.etag(channel))
      }
      return releases
    case 304:
      guard let cachedData else {
        throw UpdateError("GitHub returned an unexpected response.")
      }
      return try GitHubReleaseFeed.decode(cachedData, channel: channel)
    // No published (non-prerelease) release yet.
    case 404 where channel == .stable: return []
    case 403, 429:
      throw UpdateError(
        "GitHub is limiting requests from this network. Try again later."
      )
    default: throw UpdateError("GitHub returned HTTP \(response.statusCode).")
    }
  }

  // MARK: Offering and downloading

  private func offer(_ candidate: GitHubReleaseFeed.Candidate) {
    // Held while the dialog's modal loop runs, so a background check that
    // fires meanwhile cannot take the state from under the user's choice.
    state = .offering
    let alert = NSAlert()
    alert.messageText = "\(candidate.title) is available"
    var notes = candidate.notes.trimmingCharacters(in: .whitespacesAndNewlines)
    if notes.count > 1200 { notes = String(notes.prefix(1200)) + "…" }
    alert.informativeText =
      "You have Swiftty \(current.map(String.init(describing:)) ?? "unknown"); "
      + "the update is \(candidate.version)"
      + (candidate.prerelease ? " (preview)" : "") + "."
      + (notes.isEmpty ? "" : "\n\n\(notes)")
    alert.addButton(withTitle: "Download and Install")
    alert.addButton(withTitle: "Later")
    alert.addButton(withTitle: "Skip This Version")
    alert.addButton(withTitle: "View on GitHub")
    let choice = alert.runModal()
    state = .idle
    switch choice {
    case .alertFirstButtonReturn: download(candidate, userInitiated: true)
    case .alertThirdButtonReturn:
      defaults.set(candidate.version.description, forKey: Key.skipped)
    case Self.fourthButton: NSWorkspace.shared.open(candidate.page)
    default: break
    }
  }

  private func download(
    _ candidate: GitHubReleaseFeed.Candidate,
    userInitiated: Bool
  ) {
    guard state == .idle else { return }
    state = .downloading(candidate.version)
    let currentBundle = currentBundle
    let downloader = UpdateDownloader(
      transport: userInitiated ? transport : backgroundTransport,
      root: cache,
      validate: { app in
        try MuxUpdateBundle.validateUpdate(app, replacing: currentBundle)
      }
    )
    Task {
      do {
        let app = try await downloader.prepare(candidate)
        removeDownloads(except: app)
        let prepared = Prepared(version: candidate.version, app: app)
        state = .ready(prepared)
        if userInitiated {
          confirmInstall(prepared)
        } else {
          notify(
            "Swiftty \(candidate.version.short) is ready to install",
            "Choose Install and Relaunch in the swiftty menu. Your sessions keep running."
          )
        }
      } catch {
        state = .idle
        if let error = error as? UpdateError, error.rejected {
          defaults.set(candidate.version.description, forKey: Key.rejected)
        }
        if userInitiated {
          NSAlert.show(
            "The update could not be downloaded.",
            String(describing: error)
          )
        } else {
          NSLog("Swiftty update download: %@", String(describing: error))
        }
      }
    }
  }

  // MARK: Installing

  private func confirmInstall(_ prepared: Prepared) {
    guard state == .ready(prepared) else { return }
    // Held while the dialog is open, so a background check cannot replace
    // the download the user is about to install.
    state = .offering
    let alert = NSAlert()
    alert.messageText =
      "Install Swiftty \(prepared.version.short) and relaunch?"
    alert.informativeText =
      "Swiftty quits and reopens. Terminal sessions keep running and reattach after the relaunch."
    alert.addButton(withTitle: "Install and Relaunch")
    alert.addButton(withTitle: "Later")
    guard alert.runModal() == .alertFirstButtonReturn else {
      state = .ready(prepared)
      return
    }
    state = .installing
    let app = prepared.app
    Task {
      do {
        try await installation.install(app)
        state = .idle
      } catch {
        // A verified download that is still there can be retried.
        state =
          FileManager.default.fileExists(atPath: app.path)
          ? .ready(prepared) : .idle
        if !(error is CancellationError) {
          NSAlert.show(
            "The update was not installed.",
            String(describing: error)
          )
        }
      }
    }
  }

  // MARK: Scheduling

  private func reschedule() {
    scheduler?.invalidate()
    scheduler = nil
    guard settings.check, isAvailable else { return }
    let scheduler = NSBackgroundActivityScheduler(
      identifier: "\(Bundle.main.bundleIdentifier ?? "swiftty").update-check"
    )
    scheduler.repeats = true
    scheduler.interval = Self.checkInterval
    scheduler.tolerance = 4 * 60 * 60
    scheduler.qualityOfService = .utility
    scheduler.schedule { [weak self] completion in
      Task { @MainActor in
        if let self, !ProcessInfo.processInfo.isLowPowerModeEnabled {
          self.check(userInitiated: false)
        }
        completion(.finished)
      }
    }
    self.scheduler = scheduler
    // The scheduler's first run is an interval away; catch up shortly after
    // launch when the last check is older than that.
    let last = defaults.object(forKey: Key.lastCheck) as? Date ?? .distantPast
    if Date().timeIntervalSince(last) >= Self.checkInterval {
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(30))
        guard let self, self.settings.check else { return }
        self.check(userInitiated: false)
      }
    }
  }

  // MARK: Downloads on disk

  /// Keeps the newest prepared download that is still newer than this app
  /// and re-verifies it off the main actor; everything else is removed.
  private func restorePreparedDownload() {
    guard let current, isAvailable else { return }
    let prepared = UpdateDownloader.preparedApps(in: cache)
      .filter { $0.version > current }.max { $0.version < $1.version }
    removeDownloads(except: prepared?.app)
    guard let prepared else { return }
    let currentBundle = currentBundle
    Task {
      let verified =
        await Task.detached {
          do {
            try MuxUpdateBundle.validateUpdate(
              prepared.app,
              replacing: currentBundle
            )
            return true
          } catch { return false }
        }
        .value
      let ready = Prepared(version: prepared.version, app: prepared.app)
      switch state {
      // A check that started meanwhile decides whether it is still newest.
      case .checking(nil) where verified: state = .checking(ready)
      case .idle where verified: state = .ready(ready)
      case .idle, .checking(nil): removeDownloads(except: nil)
      // A download or install started meanwhile owns the directory now.
      default: break
      }
    }
  }

  /// Removes every download directory except the one holding `keep`.
  private func removeDownloads(except keep: URL?) {
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: cache,
        includingPropertiesForKeys: nil
      )) ?? []
    for entry in entries where entry.hasDirectoryPath {
      if let keep,
        keep.standardizedFileURL.path.hasPrefix(
          entry.standardizedFileURL.path + "/"
        )
      {
        continue
      }
      try? FileManager.default.removeItem(at: entry)
    }
  }

  // MARK: Presentation

  private func notify(_ title: String, _ body: String) {
    Task {
      let center = UNUserNotificationCenter.current()
      do {
        // Provisional: delivered quietly to Notification Center, no prompt.
        guard
          try await center.requestAuthorization(options: [.alert, .provisional])
        else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        try await center.add(
          UNNotificationRequest(
            identifier: "swiftty-update",
            content: content,
            trigger: nil
          )
        )
      } catch {
        NSLog("Swiftty update notification: %@", String(describing: error))
      }
    }
  }
}

extension NSAlert {
  static func show(_ message: String, _ information: String) {
    let alert = NSAlert()
    alert.messageText = message
    alert.informativeText = information
    alert.runModal()
  }
}
