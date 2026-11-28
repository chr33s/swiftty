import Foundation
@testable import RoamingApp
import SSHClient
import SwifttyConfig
import Testing

/// docs/specs/roaming.md §9.1: ordinary SSH recovery bursts and settings.
@Suite
struct ConnectionResilienceTests {
  @Test
  func burstsBackOffThenCoolDown() {
    var schedule = RecoverySchedule(attemptsPerBurst: 3)
    #expect(schedule.next() == .seconds(1))
    #expect(schedule.next() == .seconds(2))
    #expect(schedule.next() == .seconds(4))
    #expect(schedule.isCoolingDown)
    // The intent survives the burst, at a slower pace.
    #expect(schedule.next() == RecoverySchedule.cooldown)
    #expect(schedule.next() == RecoverySchedule.cooldown)
    #expect(schedule.total == 5)
  }

  @Test
  func aTriggerStartsAFreshBurstAtOnce() {
    var schedule = RecoverySchedule(attemptsPerBurst: 2)
    _ = schedule.next()
    _ = schedule.next()
    #expect(schedule.isCoolingDown)
    schedule.trigger()
    #expect(!schedule.isCoolingDown)
    #expect(schedule.next() == .zero)
    #expect(schedule.next() == .seconds(2))
    #expect(schedule.isCoolingDown)
    #expect(schedule.next() == RecoverySchedule.cooldown)
  }

  @Test
  func longBurstsCapTheirDelay() {
    var schedule = RecoverySchedule(attemptsPerBurst: 10)
    let delays = (0 ..< 10).map { _ in schedule.next() }
    #expect(delays.last == .seconds(15))
    #expect(delays.allSatisfy { $0 <= .seconds(15) })
  }

  @Test
  func settingsAreTheConfigurationsConnectionSection() throws {
    let config = try ConfigLoader.decode(
      #"{"connection": {"force_ipv4": true, "attempts_per_burst": 5}}"#
    )
    #expect(config.connection.forceIPv4)
    #expect(config.connection.attemptsPerBurst == 5)
    #expect(config.connection.autoReconnect)
    #expect(config.connection.keepalive == .standard)
    #expect(ConnectionConfig(keepAlive: false).keepalive == nil)
    for body in [
      #"{"connection": {"attempts_per_burst": 99}}"#,
      #"{"connection": {"probe_interval": 1}}"#,
      #"{"connection": {"forceIPv4": true}}"#,
    ] { #expect(throws: ConfigError.self) { try ConfigLoader.decode(body) } }
  }
}
