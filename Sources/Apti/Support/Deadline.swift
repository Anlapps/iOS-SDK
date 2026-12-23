import Foundation

/// One wait shared by several steps.
struct Deadline: Sendable {
    let end: ContinuousClock.Instant

    init(from start: ContinuousClock.Instant = .now, after seconds: TimeInterval) {
        end = start + .seconds(max(seconds, 0))
    }

    var remaining: TimeInterval {
        let left = ContinuousClock.now.duration(to: end)
        return max(Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18, 0)
    }

    /// The task's value if it comes in time. The task goes on either way.
    func value<Value: Sendable>(of task: Task<Value, Never>) async -> Value? {
        await firstResult(within: remaining) { await task.value }
    }
}
