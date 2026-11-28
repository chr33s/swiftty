#if !os(tvOS)
import Foundation
import SessionCore
import SSHClient

/// Recovery changes ownership only after staging succeeds. A new remote
/// temporary name and fresh overwrite decision keep unknown old remote state
/// untouched.
package enum TransferRecovery {
  package static func prepare(
    _ original: TransferManifest,
    staging: URL,
    partial: URL,
    prepareUpload:
      @Sendable (URL, String, URL, Bool) async throws -> TransferManifest
  ) async throws -> TransferManifest {
    if original.isComplete { return original }
    let fresh: TransferManifest
    switch original.direction {
    case .upload:
      fresh = try await prepareUpload(
        URL(fileURLWithPath: original.localPath),
        original.remotePath,
        staging,
        false
      )
    case .download:
      guard let destination = original.localDestinationPath else {
        throw SFTPTransferError.invalidManifest
      }
      try FileManager.default.createDirectory(
        at: partial,
        withIntermediateDirectories: true
      )
      fresh = try SFTPTransfers.prepareDownload(
        remotePath: original.remotePath,
        temporaryDirectory: partial,
        destination: URL(fileURLWithPath: destination)
      )
    }
    return TransferManifest(
      id: original.id,
      direction: fresh.direction,
      localPath: fresh.localPath,
      remotePath: fresh.remotePath,
      remoteTemporaryPath: fresh.remoteTemporaryPath,
      localDestinationPath: fresh.localDestinationPath,
      overwriteExisting: false,
      sourceSize: fresh.sourceSize,
      sourceSHA256: fresh.sourceSHA256
    )
  }
}
/// A local-only checkpoint can be reviewed after its host is bound to a cloud
/// account. Recovery restarts unfinished work without old handles or overwrite
/// consent.
package struct SavedTransfer: Hashable, Sendable, Identifiable {
  package let owner: HostDataOwner
  package let manifest: TransferManifest

  package init(
    owner: HostDataOwner,
    manifest: TransferManifest
  ) {
    self.owner = owner
    self.manifest = manifest
  }
  package var id: UUID { manifest.id }

  package func canRecover(for target: HostDataOwner) -> Bool {
    owner.account == nil && target.account != nil
      && owner.hasSameEndpoint(as: target)
  }
}
#endif
