import Foundation
import Testing
@testable import Apti

@Suite struct TimeoutTests {
    @Test func returnsTheAnswerInTime() async {
        let value = await firstResult(within: 5) { 42 }
        #expect(value == 42)
    }

    /// StoreKit's calls ignore cancellation; the caller is still let go on time.
    @Test func givesUpOnWorkThatIgnoresCancellation() async {
        let started = Date()
        let value: Int? = await firstResult(within: 0.1) {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { done.resume() }
            }
            return 1
        }
        #expect(value == nil)
        #expect(Date().timeIntervalSince(started) < 0.9)
    }
}
