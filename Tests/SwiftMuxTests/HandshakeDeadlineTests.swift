import Dispatch
import Foundation
import SwiftMuxClient
import SwiftMuxProtocol
import SwiftMuxXPC
import Synchronization
import Testing

struct HandshakeDeadlineTests {
  @Test(arguments: [false, true])
  func closedConnectionAtHandshakeHandoffIsRejected(
    _ peerClose: Bool
  ) async throws {
    let peer = HandshakeDeadlinePeer(held: "none")
    defer { peer.close() }
    let observed = Mutex(false)
    await #expect {
      _ = try await MuxConnection.connect(
        endpoint: peer.listener.endpoint,
        frontend: .control,
        beforeHandshakeTimeoutForTesting: nil,
        beforeReturnForTesting: { connection in
          if peerClose {
            peer.close()
            do {
              let event = try await connection.nextEvent(timeout: .seconds(1))
              try #require(event == nil)
            } catch {
              let error = try #require(error as? MuxError)
              try #require(error.code == .connectionLost)
            }
          } else {
            await connection.close()
          }
          observed.withLock { $0 = true }
        }
      )
    } throws: {
      guard let error = $0 as? MuxError else { return false }
      return error.code == .connectionLost
        && (peerClose || error.message == "closed")
    }
    #expect(observed.withLock { $0 })
  }

  @Test
  func handshakeDeadlineRejectsLateWelcomeBeforeTimeoutCallback() async throws {
    let peer = HandshakeDeadlinePeer(held: "hello")
    defer { peer.close() }
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    let entered = Mutex(false)
    let connect = Task {
      try await MuxConnection.connect(
        endpoint: peer.listener.endpoint,
        frontend: .control,
        beforeHandshakeTimeoutForTesting: {
          entered.withLock { $0 = true }
          for await _ in gate.stream { break }
        }
      )
    }
    defer { connect.cancel() }
    let deadline =
      ContinuousClock.now + .seconds(MuxConnection.handshakeTimeout + 1)
    while !entered.withLock({ $0 }), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(entered.withLock { $0 })
    try #require(peer.hasHeldReply)
    peer.releaseHeldReply()
    switch await connect.result {
    case let .success(connection):
      await connection.close()
      Issue.record(
        "welcome after the five-second deadline completed the handshake"
      )
    case let .failure(error):
      #expect((error as? MuxError)?.code == .connectionLost)
    }
    #expect(await waitUntil { peer.closed.withLock { $0 } })
  }

  private func waitUntil(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(1)
    while !predicate(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(2))
    }
    return predicate()
  }
}

private final class HandshakeDeadlinePeer: Sendable {
  let listener: SMXListener
  let commands = Mutex<[String]>([])
  let quiescing = Mutex(false)
  let closed = Mutex(false)
  let helloReceived = Mutex(false)
  private let channels = Mutex<[SMXChannel]>([])
  private let server = ServerInstanceID()
  private let heldReply = Mutex<(ServerMessage, SMXChannel)?>(nil)
  var hasHeldReply: Bool { heldReply.withLock { $0 != nil } }

  init(held: String) {
    let queue = DispatchQueue(label: "handshake-deadline-peer")
    listener = SMXListener(anonymousOn: queue)
    listener.activate(connectionQueue: queue) { [weak self] channel in
      guard let self else {
        channel.cancel();
        return
      }
      channels.withLock { $0.append(channel) }
      channel.activate { [weak self] event in
        guard let self else { return }
        if case .closed = event {
          closed.withLock { $0 = true };
          return
        }
        guard case let .message(data) = event,
          let message = try? SMXCodec.decode(
            ClientMessage.self,
            from: data,
            limit: 1 << 20
          )
        else { return }
        switch message {
        case .hello:
          helloReceived.withLock { $0 = true }
          let welcome = ServerMessage.welcome(
            Welcome(
              protocolVersion: SMX.protocolVersion,
              build: SMX.build,
              server: server,
              acceptedProfile: nil,
              limits: .standard,
              innerTerm: SMX.innerTerm,
            )
          )
          if held == "hello" {
            heldReply.withLock { $0 = (welcome, channel) }
            return
          }
          send(welcome, on: channel)
        case let .request(id, command):
          let name: String
          let reply: MuxReply
          switch command {
          case let .quiesce(on):
            quiescing.withLock { $0 = on }
            name = on ? "quiesce" : "resume"
            reply = on && held == "quiesceReply" ? .workspaces([]) : .ok
          case .endAllWorkspaces:
            name = "end"
            reply = held == "endReply" ? .workspaces([]) : .ok
          case .status:
            name = "status"
            if held == "notQuiescing" { quiescing.withLock { $0 = false } }
            reply = .status(
              ServiceStatus(
                server: held == "wrongServer" ? ServerInstanceID() : server,
                build: SMX.build,
                pid: getpid(),
                startedAt: Date(),
                workspaces: 0,
                panes: 0,
                attached: false,
                quiescing: quiescing.withLock { $0 },
                innerTerm: SMX.innerTerm,
              )
            )
          default:
            Issue.record("unexpected update command")
            return
          }
          commands.withLock { $0.append(name) }
          let message = ServerMessage.reply(id: id, result: .success(reply))
          if name == held {
            heldReply.withLock { $0 = (message, channel) }
            return
          }
          if held == "slow", name != "resume" {
            queue.asyncAfter(deadline: .now() + .milliseconds(70)) {
              [weak self] in self?.send(message, on: channel)
            }
          } else {
            send(message, on: channel)
          }
        default: break
        }
      }
    }
  }

  private func send(_ message: ServerMessage, on channel: SMXChannel) {
    do { try channel.send(SMXCodec.encode(message, limit: 1 << 20)) } catch {
      Issue.record("could not send update reply: \(error)")
    }
  }

  func releaseHeldReply() {
    let reply = heldReply.withLock { value in
      defer { value = nil }
      return value
    }
    if let (message, channel) = reply { send(message, on: channel) }
  }

  func close() {
    channels.withLock { $0 }.forEach { $0.cancel() }
    listener.cancel()
  }
}
