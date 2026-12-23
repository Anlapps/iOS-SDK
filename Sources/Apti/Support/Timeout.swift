import Foundation
import os

/// Runs `operation` and gives up after `seconds`, even when the operation
/// ignores cancellation (a task group would wait for it to finish).
package func firstResult<T: Sendable>(
    within seconds: TimeInterval,
    _ operation: @escaping @Sendable () async -> T?
) async -> T? {
    await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        let gate = ResumeOnce(continuation)
        let work = Task {
            gate.resume(with: await operation())
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
            gate.resume(with: nil)
            work.cancel()
        }
    }
}

/// Resumes a continuation exactly once, whichever side gets there first.
struct ResumeOnce<T: Sendable>: Sendable {
    let pending: OSAllocatedUnfairLock<CheckedContinuation<T?, Never>?>

    init(_ continuation: CheckedContinuation<T?, Never>) {
        pending = OSAllocatedUnfairLock(initialState: continuation)
    }

    func resume(with value: T?) {
        let continuation = pending.withLock { pending -> CheckedContinuation<T?, Never>? in
            defer { pending = nil }
            return pending
        }
        continuation?.resume(returning: value)
    }
}
