import Testing

/// Serializes tests that change process-wide signal dispositions (a running
/// `TerminalClient` installs and restores SIGWINCH, SIGTERM, …). Swift
/// Testing runs suites in parallel in one process, so two such tests would
/// otherwise save and restore each other's temporary dispositions.
public struct ProcessSignalsTrait: TestTrait, SuiteTrait, TestScoping {
  public var isRecursive: Bool { true }

  public func provideScope(
    for test: Test,
    testCase: Test.Case?,
    performing function: @Sendable () async throws -> Void
  ) async throws {
    // Lock per test case only: a suite's own scope (no case) must not hold
    // the lock across its children, and a case is scoped exactly once.
    guard testCase != nil else {
      try await function()
      return
    }
    await ProcessSignalsLock.shared.acquire()
    do { try await function() } catch {
      await ProcessSignalsLock.shared.release()
      throw error
    }
    await ProcessSignalsLock.shared.release()
  }
}

extension Trait where Self == ProcessSignalsTrait {
  /// The test changes process-wide signal dispositions.
  public static var processSignals: Self { ProcessSignalsTrait() }
}

private actor ProcessSignalsLock {
  static let shared = ProcessSignalsLock()
  private var held = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func acquire() async {
    if !held {
      held = true
      return
    }
    await withCheckedContinuation { waiters.append($0) }
  }

  /// Hands the lock straight to the next waiter, if any.
  func release() {
    if waiters.isEmpty { held = false } else { waiters.removeFirst().resume() }
  }
}
