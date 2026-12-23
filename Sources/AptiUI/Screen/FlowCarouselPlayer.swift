import Apti
import Foundation

/// The time a carousel plays in: the screen's in the app, one turned by hand in tests.
@MainActor
protocol FlowClock: AnyObject {
    /// Seconds, only going forward.
    var now: TimeInterval { get }
    /// Runs `work` once, `seconds` from now, unless it is cancelled first.
    func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> any FlowTimer
    /// Runs `work` at each frame the screen draws, from the next one on, until it is cancelled.
    func everyFrame(_ work: @escaping @MainActor () -> Void) -> any FlowTimer
}

@MainActor
protocol FlowTimer: AnyObject {
    func cancel()
}

/// Plays a carousel that turns by itself or has dots (docs/flows-behaviour.md, "Carousel"), and says
/// which slide it is on. It moves the box's own scroll offset, the one the user's finger moves: so
/// there is one position, and it goes on from wherever the user left it.
///
/// While it turns, each slide stays `delay` and the transition to the next takes `duration`. The
/// copies of the slides follow them: once the first copy is reached the box is put back at the first
/// slide, which looks the same, so the carousel always moves forward. A finger stops it at once; when
/// the finger is off and the box is still, it settles on the nearest slide and turns again 3 s later.
@MainActor
final class FlowCarouselPlayer {
    /// The slides as the box holds them, in offsets from the start side.
    struct Strip: Equatable {
        /// How far each slide's start edge is from the first one's, and, when it turns, the first
        /// copy's: where a lap ends.
        var stops: [Double]
        /// The slides drawn; a stop past them is the first copy's.
        var count: Int
        /// How far the box scrolls.
        var limit: Double
        /// It turns by itself, and the copies follow the slides.
        var turns: Bool
    }

    /// How long the box is still after the user's scroll before it settles.
    static let quiet: TimeInterval = 0.12
    static let settling: TimeInterval = 0.3
    /// After settling, the auto-scroll goes on (Adapty's iOS SDK: 3 s).
    static let resume: TimeInterval = 3

    let clock: any FlowClock
    let autoScroll: FlowElement.AutoScroll?
    private(set) var strip: Strip
    /// Where the box is scrolled from its start, and how to move it there.
    let offset: @MainActor () -> Double
    let move: @MainActor (Double) -> Void
    /// The user types in a field of the carousel: it does not turn meanwhile.
    var isTyping: @MainActor () -> Bool = { false }
    /// The user asked the system to reduce motion: it settles at once.
    var lessMotion: @MainActor () -> Bool = { false }
    /// The current slide changed.
    var onSlide: @MainActor (Int) -> Void = { _ in }

    /// The current slide: during a transition, the slide it goes to.
    private(set) var slide = 0
    /// Where the player itself put the box last: a scroll elsewhere is the user's.
    var own: Double
    var touched = false
    var timer: (any FlowTimer)?
    var frame: (any FlowTimer)?

    init(
        strip: Strip, autoScroll: FlowElement.AutoScroll?, clock: any FlowClock,
        offset: @escaping @MainActor () -> Double, move: @escaping @MainActor (Double) -> Void
    ) {
        self.strip = strip
        self.autoScroll = autoScroll
        self.clock = clock
        self.offset = offset
        self.move = move
        own = offset()
    }

    /// From the slide the box is on; when it turns, the first move comes `delay` later.
    func start() {
        stop()
        guard strip.count > 0 else { return }
        own = offset()
        go(nearest())
        if strip.turns, let autoScroll { later(autoScroll.delay / 1_000) { $0.turn() } }
    }

    func stop() {
        frame?.cancel()
        frame = nil
        timer?.cancel()
        timer = nil
    }

    /// The box moved: by the player, which is nothing new, or by the user.
    func scrolled() {
        let now = offset()
        guard abs(now - own) > 1, strip.count > 0 else { return }
        own = now
        go(nearest())
        settleSoon()
    }

    /// A finger on the carousel stops it, in the middle of a transition too.
    func fingerDown() {
        touched = true
        stop()
    }

    /// The last finger is off.
    func fingerUp() {
        touched = false
        settleSoon()
    }

    /// The same slides, of other sizes: the box stays on its slide.
    func resize(_ strip: Strip) {
        guard strip != self.strip else { return }
        self.strip = strip
        guard strip.count > 0 else { return }
        slide = min(slide, strip.count - 1)
        if !touched, frame == nil { put(stop(of: slide)) }
    }
}

private extension FlowCarouselPlayer {
    /// The stops of the slides and, when it turns, the first copy's: a lap's end is its start.
    var lap: [Double] { Array(strip.stops.prefix(strip.turns ? strip.count + 1 : strip.count)) }

    /// With the copies after the slides the box goes on to each of them.
    var limit: Double { strip.turns ? .infinity : strip.limit }

    /// How far into its lap the box is: a lap further looks the same.
    func within(_ stops: [Double]) -> Double {
        let length = stops.count > strip.count ? stops[strip.count] : 0
        return length > 0 ? max(0, offset()).truncatingRemainder(dividingBy: length) : offset()
    }

    /// The slide the box is on; `count` is the first one again, seen from the last.
    func nearest() -> Int {
        let stops = lap
        return FlowCarouselMath.currentSlide(offset: within(stops), stops: stops, limit: limit)
    }

    func stop(of slide: Int) -> Double {
        let stops = lap
        return min(stops.indices.contains(slide) ? stops[slide] : 0, limit)
    }

    func go(_ target: Int) {
        slide = target % strip.count
        onSlide(slide)
    }

    func put(_ value: Double) {
        move(value)
        // Read back: the box may round it.
        own = offset()
    }

    func later(_ seconds: TimeInterval, _ work: @escaping @MainActor (FlowCarouselPlayer) -> Void) {
        timer = clock.after(seconds) { [weak self] in
            guard let self else { return }
            self.timer = nil
            work(self)
        }
    }

    /// Moves to `target`, asking where it is at every frame, for a size may change meanwhile.
    func glide(to target: Int, seconds: TimeInterval, easing: String, then: @escaping @MainActor (FlowCarouselPlayer) -> Void) {
        let from = within(lap)
        put(from)
        go(target)
        let began = clock.now
        frame = clock.everyFrame { [weak self] in
            guard let self else { return }
            let progress = seconds <= 0 ? 1 : (self.clock.now - began) / seconds
            self.put(from + (self.stop(of: target) - from) * FlowCarouselMath.eased(easing, progress))
            guard progress >= 1 else { return }
            self.frame?.cancel()
            self.frame = nil
            if target == self.strip.count { self.put(0) }
            then(self)
        }
    }

    func turn() {
        guard let autoScroll, strip.count > 0 else { return }
        if isTyping() {
            later(Self.resume) { $0.turn() }
            return
        }
        glide(to: nearest() % strip.count + 1, seconds: autoScroll.duration / 1_000, easing: autoScroll.easing) {
            $0.later(autoScroll.delay / 1_000) { $0.turn() }
        }
    }

    func settle() {
        glide(to: nearest(), seconds: lessMotion() ? 0 : Self.settling, easing: "ease-in-out") {
            if $0.strip.turns { $0.later(Self.resume) { $0.turn() } }
        }
    }

    func settleSoon() {
        stop()
        guard !touched else { return }
        later(Self.quiet) { $0.settle() }
    }
}

/// What the web renderer's `motion.ts` computes, for the same results.
enum FlowCarouselMath {
    /// How far a movement is, 0 to 1, at `progress` of its time; anything but `linear` is CSS's
    /// `ease-in-out`.
    static func eased(_ easing: String, _ progress: Double) -> Double {
        if progress <= 0 { return 0 }
        if progress >= 1 { return 1 }
        if easing == "linear" { return progress }
        // cubic-bezier(0.42, 0, 0.58, 1): its time only rises along the curve, so the point is halved to.
        var low = 0.0
        var high = 1.0
        for _ in 0..<24 {
            let s = (low + high) / 2
            let time = 3 * (1 - s) * (1 - s) * s * 0.42 + 3 * (1 - s) * s * s * 0.58 + s * s * s
            if time < progress { low = s } else { high = s }
        }
        return 3 * (1 - low) * low * low + low * low * low
    }

    /// The slide a box scrolled by `offset` of at most `limit` is on: the one whose start edge is
    /// nearest. The last slides may be too few to scroll to: at the end of the strip it is the last
    /// one. Where nothing scrolls it is the first.
    static func currentSlide(offset: Double, stops: [Double], limit: Double) -> Int {
        guard limit > 0 else { return 0 }
        var nearest = 0
        var least = Double.infinity
        for (index, stop) in stops.enumerated() {
            let away = abs(min(stop, limit) - offset)
            if away > least { continue }
            nearest = index
            least = away
        }
        return nearest
    }
}
