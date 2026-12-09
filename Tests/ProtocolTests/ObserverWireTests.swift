import Foundation
@testable import ScreenProtocol
import SessionCore
import Testing

/// RST/1 observers (docs/specs/roaming.md §7.7): roles, `LeaseState`,
/// `TakeControl` and the `observe` feature.
struct ObserverWireTests {
  private func roundTrip(_ message: ControlMessage) throws -> ControlMessage {
    try ControlRecord.decodeBody(ControlRecord.encode(message).dropFirst(4))
  }

  @Test
  func `observer messages round-trip`() throws {
    let lease = ControlMessage.leaseState(
      epoch: 3,
      .init(leaseGeneration: 7, holderTransport: "local", holderFrontend: "native")
    )
    #expect(try roundTrip(lease) == lease)
    #expect(lease.epoch == 3 && lease.typeName == "LeaseState")
    let take = ControlMessage.takeControl(epoch: 3, expectedLease: 7)
    #expect(try roundTrip(take) == take)
    #expect(take.typeName == "TakeControl")
    let attached = ControlMessage.attached(
      .init(
        attachmentEpoch: 4,
        writerID: .random(),
        lastFullyAppliedInputSequence: 0,
        resizeRevision: 0,
        features: [.paneFrames, .mouseWheel, .observe],
        role: .observer
      )
    )
    #expect(try roundTrip(attached) == attached)
  }

  @Test
  func `observe is advertised by name and roles are optional`() throws {
    #expect(RSTFeatures.supported.contains(.observe))
    #expect(RSTFeatures(names: ["observe"]) == .observe)
    // An older host's Attached has no role: the client is the controller.
    let body = Data(
      #"{"type":"Attached","attachmentEpoch":"1","writerID":"00000000000000000000000000000001","lastFullyAppliedInputSequence":"0","resizeRevision":"0"}"#
        .utf8
    )
    guard case let .attached(a) = try JSONDecoder().decode(ControlMessage.self, from: body)
    else { throw CancellationError() }
    #expect(a.role == nil)
  }

  @Test
  func `oversized lease holders are rejected`() {
    let long = String(repeating: "x", count: 33)
    let body = Data(
      #"{"type":"LeaseState","attachmentEpoch":"1","leaseGeneration":"2","holderTransport":"\#(long)"}"#
        .utf8
    )
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(ControlMessage.self, from: body)
    }
  }
}
