import Foundation
import Testing
@testable import Apti
@testable import AptiUI

/// Time turned by hand, a frame of 1/60 s at a time: what is due runs in order.
@MainActor
final class HandClock: FlowClock {
    final class Timer: FlowTimer {
        var isCancelled = false

        func cancel() {
            isCancelled = true
        }
    }

    var now: TimeInterval = 0
    var timers: [(at: TimeInterval, timer: Timer, work: @MainActor () -> Void)] = []
    var frames: [(timer: Timer, work: @MainActor () -> Void)] = []

    func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> any FlowTimer {
        let timer = Timer()
        timers.append((now + seconds, timer, work))
        return timer
    }

    func everyFrame(_ work: @escaping @MainActor () -> Void) -> any FlowTimer {
        let timer = Timer()
        frames.append((timer, work))
        return timer
    }

    func advance(_ seconds: TimeInterval) {
        let end = now + seconds
        while now < end - 1e-9 {
            now = min(now + 1.0 / 60, end)
            timers.removeAll { $0.timer.isCancelled }
            while let next = timers.enumerated().filter({ $0.element.at <= now + 1e-9 }).min(by: { $0.element.at < $1.element.at }) {
                timers.remove(at: next.offset)
                next.element.work()
                timers.removeAll { $0.timer.isCancelled }
            }
            for frame in frames where !frame.timer.isCancelled { frame.work() }
            frames.removeAll { $0.timer.isCancelled }
        }
    }
}

/// A box the player moves, as a scroll view's offset from its start.
@MainActor
final class Box {
    var position = 0.0
    var positions: [Double] = []
    var slides: [Int] = []
    var isTyping = false

    func player(
        _ stops: [Double], count: Int, limit: Double, turns: Bool, autoScroll: FlowElement.AutoScroll?, clock: HandClock
    ) -> FlowCarouselPlayer {
        let player = FlowCarouselPlayer(
            strip: .init(stops: stops, count: count, limit: limit, turns: turns), autoScroll: autoScroll, clock: clock,
            offset: { [unowned self] in self.position },
            move: { [unowned self] in
                self.position = $0
                self.positions.append($0)
            }
        )
        player.onSlide = { [unowned self] in self.slides.append($0) }
        return player
    }

    /// The user's finger moves it.
    func drag(to position: Double, _ player: FlowCarouselPlayer) {
        self.position = position
        player.scrolled()
    }
}

func autoScroll(duration: Double, delay: Double, easing: String = "ease-in-out") throws -> FlowElement.AutoScroll {
    try JSONDecoder().decode(FlowElement.AutoScroll.self, from: Data(#"{"duration":\#(duration),"delay":\#(delay),"easing":"\#(easing)"}"#.utf8))
}

@MainActor
@Suite("A carousel's player, as Adapty's")
struct CarouselPlayerTests {
    /// Six slides of 342 points 24 apart: a lap is 2,196 points.
    let show = [0.0, 366, 732, 1_098, 1_464, 1_830, 2_196]

    @Test("A slide stays `delay`; the next comes in `duration`, and is the current one as it begins")
    func slideShow() throws {
        let clock = HandClock()
        let box = Box()
        let player = box.player(show, count: 6, limit: 1_800, turns: true, autoScroll: try autoScroll(duration: 400, delay: 1_400), clock: clock)
        player.start()
        clock.advance(1.39)
        #expect(box.position == 0 && player.slide == 0)
        clock.advance(0.03)
        #expect(player.slide == 1 && box.position < 10)
        clock.advance(0.18)
        #expect(abs(box.position - 183) < 25)
        clock.advance(0.25)
        #expect(box.position == 366)
        clock.advance(1.3)
        #expect(box.position == 366)
        clock.advance(0.5)
        #expect(box.position > 366)
    }

    @Test("After the last slide the first comes in from the end side: always forward, then back at the start")
    func forward() throws {
        let clock = HandClock()
        let box = Box()
        let player = box.player(show, count: 6, limit: 1_800, turns: true, autoScroll: try autoScroll(duration: 400, delay: 1_400), clock: clock)
        player.start()
        clock.advance(6 * 1.8 + 0.2)
        let reset = try #require(box.positions.lastIndex(of: 0))
        let before = Array(box.positions[..<reset])
        #expect(before == before.sorted())
        #expect(before.last == 2_196)
        #expect(box.position == 0 && player.slide == 0)
        #expect(box.slides == [0, 1, 2, 3, 4, 5, 0])
    }

    @Test("A strip that glides without a stop: 3000 and 50, linear")
    func glides() throws {
        let clock = HandClock()
        let box = Box()
        let stops = (0...8).map { Double($0) * 132 }
        let player = box.player(stops, count: 8, limit: 700, turns: true, autoScroll: try autoScroll(duration: 3_000, delay: 50, easing: "linear"), clock: clock)
        player.start()
        clock.advance(0.05 + 1.5)
        #expect(abs(box.position - 66) < 3)
        clock.advance(1.5 + 0.05 + 1.5)
        #expect(abs(box.position - 198) < 3)
    }

    @Test("A finger stops it at once; once off, it settles on the nearest slide and goes on 3 s later")
    func finger() throws {
        let clock = HandClock()
        let box = Box()
        let player = box.player(show, count: 6, limit: 1_800, turns: true, autoScroll: try autoScroll(duration: 400, delay: 1_400), clock: clock)
        player.start()
        clock.advance(1.6)
        player.fingerDown()
        let held = box.position
        #expect(held > 0 && held < 366)
        clock.advance(1)
        #expect(box.position == held)
        box.drag(to: 500, player)
        #expect(player.slide == 1)
        clock.advance(2)
        #expect(box.position == 500)
        player.fingerUp()
        clock.advance(Double(FlowCarouselPlayer.quiet + FlowCarouselPlayer.settling) + 0.05)
        #expect(box.position == 366)
        clock.advance(2.8)
        #expect(box.position == 366)
        clock.advance(0.2 + 0.45)
        #expect(box.position == 732 && player.slide == 2)
    }

    @Test("A scroll that goes on after the finger settles only once it is still")
    func momentum() throws {
        let clock = HandClock()
        let box = Box()
        let player = box.player(show, count: 6, limit: 1_800, turns: false, autoScroll: nil, clock: clock)
        player.start()
        player.fingerDown()
        box.drag(to: 300, player)
        player.fingerUp()
        for step in 1...10 {
            clock.advance(0.05)
            box.drag(to: 300 + Double(step) * 50, player)
        }
        #expect(box.position == 800)
        clock.advance(0.5)
        #expect(box.position == 732)
    }

    @Test("Dots alone: it settles, and never turns")
    func dotsAlone() throws {
        let clock = HandClock()
        let box = Box()
        let player = box.player(show, count: 6, limit: 1_800, turns: false, autoScroll: nil, clock: clock)
        player.start()
        clock.advance(10)
        #expect(box.position == 0)
        box.drag(to: 1_000, player)
        clock.advance(1)
        #expect(box.position == 1_098 && player.slide == 3)
        clock.advance(10)
        #expect(box.position == 1_098)
    }

    @Test("At the end of a strip that scrolls no further the current slide is the last")
    func end() throws {
        let clock = HandClock()
        let box = Box()
        let stops = (0..<8).map { Double($0) * 132 }
        let player = box.player(stops, count: 8, limit: 683, turns: false, autoScroll: nil, clock: clock)
        player.start()
        box.drag(to: 683, player)
        #expect(player.slide == 7)
        clock.advance(1)
        #expect(box.position == 683)
        #expect(FlowCarouselMath.currentSlide(offset: 50, stops: stops, limit: 0) == 0)
    }

    @Test("With less motion it settles at once")
    func lessMotion() throws {
        let clock = HandClock()
        let box = Box()
        let player = box.player(show, count: 6, limit: 1_800, turns: false, autoScroll: nil, clock: clock)
        player.lessMotion = { true }
        player.start()
        player.fingerDown()
        box.drag(to: 400, player)
        player.fingerUp()
        clock.advance(FlowCarouselPlayer.quiet + 2.0 / 60)
        #expect(box.position == 366)
    }

    @Test("While the user types in it, it does not turn")
    func typing() throws {
        let clock = HandClock()
        let box = Box()
        box.isTyping = true
        let player = box.player(show, count: 6, limit: 1_800, turns: true, autoScroll: try autoScroll(duration: 400, delay: 1_400), clock: clock)
        player.isTyping = { box.isTyping }
        player.start()
        clock.advance(5)
        #expect(box.position == 0)
        box.isTyping = false
        clock.advance(3)
        #expect(box.position == 366)
    }

    @Test("Other sizes of the same slides: it stays on its slide")
    func resize() throws {
        let clock = HandClock()
        let box = Box()
        let player = box.player(show, count: 6, limit: 1_800, turns: false, autoScroll: nil, clock: clock)
        player.start()
        box.drag(to: 740, player)
        clock.advance(1)
        #expect(box.position == 732 && player.slide == 2)
        player.resize(.init(stops: show.map { $0 / 2 }, count: 6, limit: 900, turns: false))
        #expect(box.position == 366)
    }

    @Test("ease-in-out is CSS's curve; linear is the time itself")
    func easing() {
        #expect(FlowCarouselMath.eased("linear", 0.3) == 0.3)
        #expect(abs(FlowCarouselMath.eased("ease-in-out", 0.5) - 0.5) < 1e-6)
        #expect(FlowCarouselMath.eased("ease-in-out", 0.1) < 0.1 && FlowCarouselMath.eased("ease-in-out", 0.9) > 0.9)
        #expect(FlowCarouselMath.eased("ease-in-out", -1) == 0 && FlowCarouselMath.eased("ease-in-out", 2) == 1)
    }

    @Test("A carousel's dots are read; a carousel without them, or with ones it cannot read, has none")
    func decoding() throws {
        func carousel(_ extra: String) throws -> FlowElement.Carousel? {
            let json = #"{"id":"c","type":"carousel","slide":{"width":{"fixed":100},"height":"hug"},"gap":0,"children":[]\#(extra)}"#
            guard case .carousel(let carousel) = try JSONDecoder().decode(FlowElement.self, from: Data(json.utf8)).kind else { return nil }
            return carousel
        }
        let dots = try #require(try carousel(##","dots":{"size":6,"gap":6,"padding":4,"color":{"style":"line"},"activeColor":{"hex":"#aaaaaa"}}"##)?.dots)
        #expect(dots.size == 6 && dots.gap == 6 && dots.padding == 4 && dots.height == 10)
        #expect(dots.color == .style("line"))
        #expect(try carousel("")?.dots == nil)
        #expect(try carousel(#","dots":{"size":6}"#)?.dots == nil)
        #expect(try carousel(#","dots":{"size":6,"gap":6,"padding":4,"color":{"style":"line"},"activeColor":{"style":"a"},"shape":"square"}"#)?.dots != nil)
    }
}
