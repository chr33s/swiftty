#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Orders descriptor creation against process spawning (like Go's
/// `syscall.ForkLock`). Darwin has no `pipe2`, so a pipe or socket pair
/// exists briefly before `FD_CLOEXEC` is set; a spawn on another thread in
/// that window would leak both ends into the child, which then holds a
/// pipe open after its owner closed it. Creation takes the lock shared,
/// spawning exclusively.
enum SpawnLock {
  /// Never destroyed: a process-wide lock lives for the process.
  nonisolated(unsafe) private static let lock:
    UnsafeMutablePointer<pthread_rwlock_t> = {
      let lock = UnsafeMutablePointer<pthread_rwlock_t>.allocate(capacity: 1)
      precondition(pthread_rwlock_init(lock, nil) == 0)
      return lock
    }()

  /// Create descriptors and mark them close-on-exec inside `body`.
  static func creatingDescriptors<T, E: Error>(
    _ body: () throws(E) -> T
  ) throws(E) -> T {
    precondition(pthread_rwlock_rdlock(lock) == 0)
    defer { pthread_rwlock_unlock(lock) }
    return try body()
  }

  /// Spawn a process inside `body`; no descriptor is half-created meanwhile.
  static func spawning<T, E: Error>(_ body: () throws(E) -> T) throws(E) -> T {
    precondition(pthread_rwlock_wrlock(lock) == 0)
    defer { pthread_rwlock_unlock(lock) }
    return try body()
  }
}
