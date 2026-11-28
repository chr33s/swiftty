import Foundation
import SSHClient
import SwifttyConfig

extension ConnectionConfig {
  /// TCP keepalive for new connections, or `nil` when off.
  public var keepalive: SSHKeepalive? { keepAlive ? .standard : nil }
}

/// When the next automatic reconnect runs (docs/specs/roaming.md §9.1). A
/// burst tries `attemptsPerBurst` times with growing delays; once exhausted
/// the intent survives and attempts continue every `cooldown`. A trigger
/// (the app returning to the foreground or a network path change) starts a
/// fresh burst at once. Pure, so it is tested without a network.
struct RecoverySchedule: Equatable, Sendable {
  static let burstDelays: [Duration] = [
    .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15),
  ]
  static let cooldown: Duration = .seconds(60)

  let attemptsPerBurst: Int
  /// Attempts made in the current burst.
  private(set) var attempt = 0
  /// Total attempts since the connection was lost.
  private(set) var total = 0
  /// A trigger asked for the next attempt without delay.
  private var immediate = false

  init(attemptsPerBurst: Int) {
    self.attemptsPerBurst = max(1, attemptsPerBurst)
  }

  /// Whether the current burst has no attempts left.
  var isCoolingDown: Bool { attempt >= attemptsPerBurst }

  /// The delay before the next attempt, and records that attempt.
  mutating func next() -> Duration {
    defer {
      attempt += 1
      total += 1
    }
    if immediate {
      immediate = false
      return .zero
    }
    guard attempt < attemptsPerBurst else { return Self.cooldown }
    return Self.burstDelays[min(attempt, Self.burstDelays.count - 1)]
  }

  /// A recovery trigger: the next attempt starts a fresh burst immediately.
  mutating func trigger() {
    attempt = 0
    immediate = true
  }
}

#if canImport(SwiftUI)
import SwiftUI

/// Settings → Connection: ordinary SSH recovery and transport options
/// (docs/specs/roaming.md §9.1).
struct ConnectionSettingsView: View {
  @Bindable
  var model: RoamingAppModel

  var body: some View {
    Form {
      Section {
        Toggle(
          .localized("Reconnect Automatically"),
          isOn: $model.config.connection.autoReconnect
        )
        .accessibilityIdentifier("connection.autoReconnect")
        Picker(
          .localized("Attempts per Recovery Burst"),
          selection: $model.config.connection.attemptsPerBurst
        ) {
          ForEach(Array(ConnectionConfig.attemptRange), id: \.self) {
            Text(verbatim: "\($0)").tag($0)
          }
        }
        .disabled(!model.config.connection.autoReconnect)
        .accessibilityIdentifier("connection.attempts")
      } header: {
        Text("Ordinary SSH", bundle: #bundle)
      } footer: {
        Text(
          """
          When an ordinary SSH connection drops, Swiftty opens a new shell in the \
          same screen and tells you so. The previous shell is not resumed and \
          nothing you typed is sent again. After a burst of attempts, Swiftty \
          keeps trying once a minute; returning to the app or a network change \
          tries again at once.
          """,
          bundle: #bundle
        )
      }
      .listRowBackground(Color.clear)
      Section {
        Toggle(
          .localized("Periodic Connection Health Checks"),
          isOn: $model.config.connection.healthChecks
        )
        .accessibilityIdentifier("connection.healthChecks")
        Picker(
          .localized("Probe Interval"),
          selection: $model.config.connection.probeInterval
        ) {
          ForEach(ConnectionConfig.probeIntervals, id: \.self) {
            Text("\($0) seconds", bundle: #bundle).tag($0)
          }
        }
        .disabled(!model.config.connection.healthChecks)
        .accessibilityIdentifier("connection.probeInterval")
        Toggle(
          .localized("Keep Connections Alive"),
          isOn: $model.config.connection.keepAlive
        )
        .accessibilityIdentifier("connection.keepAlive")
        Toggle(.localized("Force IPv4"), isOn: $model.config.connection.forceIPv4)
          .accessibilityIdentifier("connection.forceIPv4")
      } header: {
        Text("Transport", bundle: #bundle)
      } footer: {
        Text(
          """
          Health checks ask the Mac to answer while a shell is open; turning them \
          off still checks once when you return to the app or the network \
          changes. Keepalive lets the network detect a silent connection. \
          Neither keeps a shell running while the app is in the background. \
          Changes apply to new connections.
          """,
          bundle: #bundle
        )
      }
      .listRowBackground(Color.clear)
    }
    .glassListBackground().navigationTitle(.localized("Connection"))
  }
}
#endif
