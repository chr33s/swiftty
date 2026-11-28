#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import Synchronization
import Testing
@testable import Swsh

/// Child tests never mutate the test runner's cwd, environment, signal policy
/// or group.
@Suite
struct SpawnTests {
  @Test
  func suspendedGroupAssemblyAndRelease() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: false
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let marker = directory.appendingPathComponent("executed")
    let spawn = DarwinSpawn()
    var owned: Set<pid_t> = []
    defer { cleanup(owned) }
    let leader = try spawn.launch(
      path: bytes("/bin/sh"),
      arguments: [
        bytes("sh"), bytes("-c"), bytes("echo released > \"$1\""),
        bytes("probe"), bytes(marker.path),
      ],
      environment: [],
      group: .suspendedLeader
    )
    owned.insert(leader)
    // A fast first command must remain alive while a later stage is delayed.
    usleep(30_000)
    #expect(kill(leader, 0) == 0)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    #expect(getpgid(leader) == leader)
    let follower = try spawn.launch(
      path: bytes("/usr/bin/true"),
      arguments: [bytes("true")],
      environment: [],
      group: .suspendedMember(leader)
    )
    owned.insert(follower)
    #expect(getpgid(follower) == leader)
    #expect(kill(-leader, SIGCONT) == 0)
    #expect(try reap(leader, owned: &owned) == 0)
    #expect(try reap(follower, owned: &owned) == 0)
    #expect(try String(contentsOf: marker, encoding: .utf8) == "released\n")
  }

  @Test
  func abortDoesNotExecuteSuspendedChild() throws {
    let spawn = DarwinSpawn()
    var owned: Set<pid_t> = []
    defer { cleanup(owned) }
    let child = try spawn.launch(
      path: bytes("/usr/bin/true"),
      arguments: [bytes("true")],
      environment: [],
      group: .suspendedLeader
    )
    owned.insert(child)
    #expect(kill(child, SIGKILL) == 0)
    #expect(try reap(child, owned: &owned) == SIGKILL)
  }

  @Test
  func inheritedModeKeepsParentGroup() throws {
    let spawn = DarwinSpawn()
    var owned: Set<pid_t> = []
    defer { cleanup(owned) }
    let child = try spawn.launch(
      path: bytes("/bin/sleep"),
      arguments: [bytes("sleep"), bytes("10")],
      environment: [],
      group: .inherited
    )
    owned.insert(child)
    #expect(getpgid(child) == getpgrp())
    #expect(kill(child, SIGKILL) == 0)
    #expect(try reap(child, owned: &owned) == SIGKILL)
  }

  @Test
  func missingExecutableReportsSpawnError() {
    #expect(throws: SystemFailure.self) {
      try DarwinSpawn()
        .launch(
          path: bytes("/swsh-nonexistent-executable"),
          arguments: [bytes("missing")],
          environment: [],
          group: .inherited
        )
    }
  }

  /// A pipe created while another thread spawns never leaks into the child
  /// (SpawnLock): once its owner closes the write end, the read end sees EOF.
  @Test
  func pipesCreatedDuringSpawnsAreNotInherited() throws {
    let spawned = Mutex<[pid_t]>([])
    let stop = Atomic<Bool>(false)
    let done = DispatchSemaphore(value: 0)
    let sleep = bytes("/bin/sleep")
    let arguments = [bytes("sleep"), bytes("5")]
    Thread {
      let spawn = DarwinSpawn()
      // Long-lived children keep any leaked descriptor open.
      while !stop.load(ordering: .relaxed), spawned.withLock({ $0.count }) < 200
      {
        if let pid = try? spawn.launch(
          path: sleep,
          arguments: arguments,
          environment: [],
          group: .inherited
        ) {
          spawned.withLock { $0.append(pid) }
        }
      }
      done.signal()
    }
    .start()
    defer {
      stop.store(true, ordering: .relaxed)
      done.wait()
      cleanup(Set(spawned.withLock { $0 }))
    }
    var leaks = 0
    for _ in 0 ..< 3000 where !stop.load(ordering: .relaxed) {
      let pipe = try OwnedFD.pipe()
      try pipe.withEnds { input, output in
        try output.close()
        leaks += input.withDescriptor { fd -> Int in
          _ = fcntl(fd, F_SETFL, O_NONBLOCK)
          // A spawn in flight holds every descriptor until its exec drops
          // the close-on-exec ones (microseconds); a leaked end stays open
          // for the 5 s child's lifetime.
          let deadline = ContinuousClock.now + .milliseconds(500)
          var byte: UInt8 = 0
          while ContinuousClock.now < deadline {
            if systemRead(fd, &byte, 1) == 0 { return 0 }
            usleep(200)
          }
          return 1
        }
      }
      if spawned.withLock({ $0.count }) >= 200 { break }
    }
    #expect(leaks == 0)
  }

  #if canImport(Darwin)
  /// A launcher payload (arguments and environment) created while another
  /// thread spawns is never inherited: it is close-on-exec from creation.
  @Test
  func payloadsCreatedDuringSpawnsAreNotInherited() throws {
    let spawned = Mutex<[pid_t]>([])
    let stop = Atomic<Bool>(false)
    let done = DispatchSemaphore(value: 0)
    let sleep = bytes("/bin/sleep")
    let arguments = [bytes("sleep"), bytes("5")]
    Thread {
      let spawn = DarwinSpawn()
      while !stop.load(ordering: .relaxed), spawned.withLock({ $0.count }) < 200
      {
        if let pid = try? spawn.launch(
          path: sleep,
          arguments: arguments,
          environment: [],
          group: .inherited
        ) {
          spawned.withLock { $0.append(pid) }
        }
      }
      done.signal()
    }
    .start()
    var joined = false
    defer {
      stop.store(true, ordering: .relaxed)
      if !joined { done.wait() }
      cleanup(Set(spawned.withLock { $0 }))
    }
    for _ in 0 ..< 3000 where spawned.withLock({ $0.count }) < 200 {
      _ = try OwnedFD.temporaryPayload()
    }
    stop.store(true, ordering: .relaxed)
    done.wait()
    joined = true
    // Each 5 s child still holds whatever it inherited.
    let leaked = spawned.withLock { $0 }.filter(holdsPayload)
    #expect(leaked.isEmpty)
  }

  private func holdsPayload(_ pid: pid_t) -> Bool {
    let stride = MemoryLayout<proc_fdinfo>.stride
    var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
    let size = proc_pidinfo(
      pid,
      PROC_PIDLISTFDS,
      0,
      &entries,
      Int32(entries.count * stride)
    )
    guard size > 0 else { return false }
    for entry in entries.prefix(Int(size) / stride)
    where entry.proc_fdtype == PROX_FDTYPE_VNODE {
      var info = vnode_fdinfowithpath()
      let length = MemoryLayout<vnode_fdinfowithpath>.size
      guard
        proc_pidfdinfo(
          pid,
          entry.proc_fd,
          PROC_PIDFDVNODEPATHINFO,
          &info,
          Int32(length)
        ) == length
      else { continue }
      let path = withUnsafeBytes(of: info.pvip.vip_path) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
      if path.contains("swsh-payload") { return true }
    }
    return false
  }
  #endif

  private func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }

  private func reap(_ pid: pid_t, owned: inout Set<pid_t>) throws -> Int32 {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while ContinuousClock.now < deadline {
      var status: Int32 = 0
      let result = waitpid(pid, &status, WNOHANG)
      if result == pid {
        owned.remove(pid)
        return status
      }
      if result < 0 && errno != EINTR { throw SystemFailure("waitpid") }
      usleep(1_000)
    }
    throw SystemFailure(
      "child failed to terminate before deadline",
      code: ETIMEDOUT
    )
  }

  private func cleanup(_ owned: Set<pid_t>) {
    for pid in owned { _ = kill(pid, SIGKILL) }
    for pid in owned {
      var status: Int32 = 0
      while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    }
  }
}
