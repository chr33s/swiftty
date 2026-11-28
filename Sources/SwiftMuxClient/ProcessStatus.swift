import Foundation

/// Runs a helper executable to completion without blocking a thread.
package enum ProcessStatus {
  /// The exit status of `executable arguments`. Standard input is empty;
  /// output goes to `output`, or is discarded; `keepStandardError` leaves
  /// standard error with this process instead. Prefer a file to a pipe for
  /// `output`, so a chatty child can never block on a full buffer.
  package static func run(
    _ executable: URL,
    _ arguments: [String],
    output: FileHandle? = nil,
    keepStandardError: Bool = false
  ) async throws -> Int32 {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output ?? FileHandle.nullDevice
    if !keepStandardError {
      process.standardError = output ?? FileHandle.nullDevice
    }
    return try await withCheckedThrowingContinuation { continuation in
      process.terminationHandler = {
        continuation.resume(returning: $0.terminationStatus)
      }
      do { try process.run() } catch {
        process.terminationHandler = nil
        continuation.resume(throwing: error)
      }
    }
  }
}
