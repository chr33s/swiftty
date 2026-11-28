import SessionCore

/// Client-side holder of the newest complete screen (spec §6, §7.3;
/// spec §A.4.3), by its envelope. Callers install only validated screens;
/// an older revision or attachment epoch never overwrites a newer one.
public struct RemoteScreenStore: Sendable {
  public enum InstallResult: Equatable, Sendable {
    case installed(generation: UInt64)
    case stale
    case wrongSession
  }

  public let sessionID: SessionID
  public private(set) var current: RSTFrameHeader?
  /// Lowest epoch accepted: raised by each `Attached`.
  public private(set) var minimumEpoch: UInt64 = 0
  /// Client-local, monotonically increasing; changes with every install
  /// and every fence, so a reconnect never looks like an unchanged frame.
  public private(set) var renderGeneration: UInt64 = 0

  public init(sessionID: SessionID) { self.sessionID = sessionID }

  /// A new attachment fences frames from older epochs.
  public mutating func fence(epoch: UInt64) {
    minimumEpoch = max(minimumEpoch, epoch)
    renderGeneration &+= 1
  }

  public mutating func install(_ header: RSTFrameHeader) -> InstallResult {
    guard header.sessionID == sessionID else { return .wrongSession }
    guard header.attachmentEpoch >= minimumEpoch else { return .stale }
    if let current {
      guard header.attachmentEpoch >= current.attachmentEpoch,
        header.resizeRevision >= current.resizeRevision
      else { return .stale }
      if header.attachmentEpoch == current.attachmentEpoch {
        guard header.screenRevision > current.screenRevision else {
          return .stale
        }
      } else {
        guard header.screenRevision >= current.screenRevision else {
          return .stale
        }
      }
    }
    current = header
    renderGeneration &+= 1
    return .installed(generation: renderGeneration)
  }
}
