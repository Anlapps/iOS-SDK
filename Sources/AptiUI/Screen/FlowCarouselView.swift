#if canImport(UIKit)
import Apti
import UIKit

/// A strip of slides the finger scrolls. With `autoScroll` or `dots` it is played slide by slide
/// (`FlowCarouselPlayer`), and the row of dots is under the slides.
final class FlowCarouselView: UIView, UIScrollViewDelegate {
    /// What scrolls: the carousel inside its border, its padding too; with dots, only the slides'
    /// part inside the padding.
    let box = UIScrollView()
    let track = UIView()
    /// The slides once more, after them: what comes after the last slide while it turns. They look
    /// and act as their slides; a screen reader reads the slides once.
    let copies = UIView()
    let slides: FlowElementGroup
    let copied: FlowElementGroup
    let dotsRow = FlowDotsView()
    var clock: any FlowClock = FlowScreenClock()
    var player: FlowCarouselPlayer?
    /// What the player was made for: another one is another player.
    var plan: Plan?
    var isRightToLeft = false
    var hasPlace = false
    /// The carousel itself moves the box: no scroll of the user's.
    var isArranging = false
    /// The last update, drawn again when the system's motion setting changes.
    var last: (placed: FlowPlaced, carousel: FlowElement.Carousel, place: CGRect, drawing: FlowDrawing)?

    struct Plan: Equatable {
        let slides: [String]
        let turns: Bool
        let autoScroll: FlowElement.AutoScroll?
        let hasDots: Bool
        let isRightToLeft: Bool
    }

    init() {
        slides = FlowElementGroup(container: track)
        copied = FlowElementGroup(container: copies)
        super.init(frame: .zero)
        semanticContentAttribute = .forceLeftToRight
        box.showsHorizontalScrollIndicator = false
        box.showsVerticalScrollIndicator = false
        box.contentInsetAdjustmentBehavior = .never
        box.semanticContentAttribute = .forceLeftToRight
        box.alwaysBounceVertical = false
        box.isDirectionalLockEnabled = true
        box.delegate = self
        track.semanticContentAttribute = .forceLeftToRight
        copies.semanticContentAttribute = .forceLeftToRight
        copies.accessibilityElementsHidden = true
        box.addSubview(track)
        box.addSubview(copies)
        addSubview(box)
        addSubview(dotsRow)
        let fingers = FlowFingerWatch()
        fingers.onDown = { [weak self] in self?.player?.fingerDown() }
        fingers.onUp = { [weak self] in self?.player?.fingerUp() }
        box.addGestureRecognizer(fingers)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not made from a file")
    }

    /// - Parameter place: the carousel inside its border.
    func update(_ placed: FlowPlaced, carousel: FlowElement.Carousel, in place: CGRect, drawing: FlowDrawing) {
        guard let strip = placed.track else { return }
        last = (placed, carousel, place, drawing)
        isArranging = true
        defer { isArranging = false }
        // Where the box was, from its start: it stays there whatever its new size.
        let previous = hasPlace ? offset() : 0
        let node = placed.node
        isRightToLeft = drawing.isRightToLeft
        frame = drawing.snap(place)

        // With dots the padding is around the slides and the row under them, at the top, whatever
        // the height; without, it scrolls with the slides.
        let room = placed.contentRect(isRightToLeft: isRightToLeft).offsetBy(dx: -node.borderWidth, dy: -node.borderWidth)
        var shown = bounds
        var lead = node.padding.start
        var trail = node.padding.end
        var top = node.padding.top
        if let dots = carousel.dots {
            shown = CGRect(x: room.minX, y: room.minY, width: room.width, height: strip.frame.height)
            (lead, trail, top) = (0, 0, 0)
            dotsRow.update(
                dots, count: strip.slides.count, isRightToLeft: isRightToLeft, drawing: drawing,
                frame: CGRect(x: room.minX, y: shown.maxY + dots.padding, width: room.width, height: dots.size)
            )
        } else {
            dotsRow.update(nil, count: 0, isRightToLeft: isRightToLeft, drawing: drawing, frame: .zero)
        }

        let count = strip.slides.count
        let width = Double(strip.frame.width)
        let lap = width + carousel.gap
        let turns = carousel.autoScroll != nil && count > 1 && width > Double(shown.width) + 1 && FlowMotion.isAllowed
        let wide = max(lead + width + (turns ? lap : 0) + trail, Double(shown.width))
        box.frame = shown
        box.contentSize = CGSize(width: wide, height: shown.height)
        // From the start side: right to left the strip ends at the right, and its copies are before it.
        let left = isRightToLeft ? wide - lead - width : lead
        track.frame = CGRect(x: left, y: top, width: width, height: Double(strip.frame.height))
        copies.frame = track.frame.offsetBy(dx: isRightToLeft ? -lap : lap, dy: 0)
        copies.isHidden = !turns
        // The slides are only places: what is in them is drawn from the strip's corner.
        let children = strip.slides.map { slide in
            var child = slide.child
            child.frame = child.frame.offsetBy(dx: slide.frame.minX, dy: slide.frame.minY)
            return child
        }
        slides.update(children, from: .zero, drawing: drawing)
        copied.update(turns ? children : [], from: .zero, drawing: drawing)

        let frames = strip.slides.map { $0.frame }
        var stops = frames.map { isRightToLeft ? Double(frames[0].maxX - $0.maxX) : Double($0.minX - frames[0].minX) }
        if turns { stops.append(lap) }
        let played = FlowCarouselPlayer.Strip(stops: stops, count: count, limit: max(wide - Double(shown.width), 0), turns: turns)
        let plan = Plan(
            slides: strip.slides.map { $0.child.node.id }, turns: turns, autoScroll: carousel.autoScroll,
            hasDots: carousel.dots != nil, isRightToLeft: isRightToLeft
        )
        hasPlace = true
        guard carousel.isPaged else {
            player?.stop()
            player = nil
            self.plan = nil
            move(min(max(previous, 0), played.limit))
            return
        }
        if plan == self.plan, let player {
            player.resize(played)
            return
        }
        play(played, autoScroll: carousel.autoScroll, from: turns ? max(previous, 0) : min(max(previous, 0), played.limit))
        self.plan = plan
    }

    /// The system's motion setting changed: the carousel turns, or stops turning.
    func motionChanged() {
        guard let last else { return }
        plan = nil
        update(last.placed, carousel: last.carousel, in: last.place, drawing: last.drawing)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { player?.stop() } else { player?.start() }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isArranging else { return }
        player?.scrolled()
    }

    /// How far the box is scrolled from its start.
    func offset() -> Double {
        let x = Double(box.contentOffset.x)
        return isRightToLeft ? rest - x : x
    }

    func move(_ value: Double) {
        let x = isRightToLeft ? rest - value : value
        guard abs(Double(box.contentOffset.x) - x) > 0.001 else { return }
        let wasArranging = isArranging
        isArranging = true
        box.contentOffset = CGPoint(x: x, y: 0)
        isArranging = wasArranging
    }
}

private extension FlowCarouselView {
    /// Where the box is at its start: right to left, scrolled to its end.
    var rest: Double {
        isRightToLeft ? Double(box.contentSize.width - box.bounds.width) : 0
    }

    func play(_ strip: FlowCarouselPlayer.Strip, autoScroll: FlowElement.AutoScroll?, from previous: Double) {
        player?.stop()
        move(previous)
        let player = FlowCarouselPlayer(
            strip: strip, autoScroll: autoScroll, clock: clock,
            offset: { [weak self] in self?.offset() ?? 0 }, move: { [weak self] in self?.move($0) }
        )
        player.isTyping = { [weak self] in self.map { Self.holdsField($0.track) || Self.holdsField($0.copies) } ?? false }
        player.lessMotion = { !FlowMotion.isAllowed }
        player.onSlide = { [weak self] in self?.dotsRow.show($0) }
        self.player = player
        dotsRow.show(player.slide)
        if window != nil { player.start() }
    }

    static func holdsField(_ view: UIView) -> Bool {
        if let field = view as? UITextField, field.isFirstResponder { return true }
        return view.subviews.contains(where: holdsField)
    }
}

/// The carousel's dots, one a slide, the current slide's in its own colour. They take no touch,
/// and a screen reader does not read them: what they say is in the slides.
final class FlowDotsView: UIView {
    var dots: [UIView] = []
    var colors = (normal: UIColor.clear, current: UIColor.clear)
    var current = 0

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not made from a file")
    }

    /// - Parameter frame: the row, centred in it, in the text's direction.
    func update(_ style: FlowElement.Dots?, count: Int, isRightToLeft: Bool, drawing: FlowDrawing, frame: CGRect) {
        guard let style, count > 0 else {
            isHidden = true
            dots.forEach { $0.removeFromSuperview() }
            dots = []
            return
        }
        isHidden = false
        self.frame = drawing.snap(frame)
        colors = (drawing.flow.paint(style.color).color, drawing.flow.paint(style.activeColor).color)
        while dots.count < count {
            let dot = UIView()
            dot.isUserInteractionEnabled = false
            addSubview(dot)
            dots.append(dot)
        }
        while dots.count > count { dots.removeLast().removeFromSuperview() }
        let row = Double(count) * style.size + Double(count - 1) * style.gap
        let start = (Double(bounds.width) - row) / 2
        for (index, dot) in dots.enumerated() {
            let place = isRightToLeft ? count - 1 - index : index
            dot.frame = drawing.snap(CGRect(x: start + Double(place) * (style.size + style.gap), y: 0, width: style.size, height: style.size))
            dot.layer.cornerRadius = dot.bounds.width / 2
        }
        show(min(current, count - 1))
    }

    func show(_ slide: Int) {
        current = slide
        for (index, dot) in dots.enumerated() {
            dot.backgroundColor = index == slide ? colors.current : colors.normal
        }
    }
}

/// Sees the fingers on the carousel and takes them from no one: a scroll or a tap goes on as without it.
final class FlowFingerWatch: UIGestureRecognizer {
    var onDown: () -> Void = {}
    var onUp: () -> Void = {}
    var fingers: Set<UITouch> = []

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let wasFree = fingers.isEmpty
        fingers.formUnion(touches)
        if wasFree { onDown() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches)
    }

    override func reset() {
        super.reset()
        guard !fingers.isEmpty else { return }
        fingers = []
        onUp()
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
        false
    }

    func lift(_ touches: Set<UITouch>) {
        fingers.subtract(touches)
        guard fingers.isEmpty else { return }
        onUp()
        state = .failed
    }
}

/// The screen's time: frames from the display, timers on the main actor.
@MainActor
final class FlowScreenClock: FlowClock {
    var now: TimeInterval { CACurrentMediaTime() }

    func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> any FlowTimer {
        FlowTaskTimer(task: Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
            if !Task.isCancelled { work() }
        })
    }

    func everyFrame(_ work: @escaping @MainActor () -> Void) -> any FlowTimer {
        FlowFrameTimer(work: work)
    }
}

@MainActor
final class FlowTaskTimer: FlowTimer {
    let task: Task<Void, Never>

    init(task: Task<Void, Never>) {
        self.task = task
    }

    func cancel() {
        task.cancel()
    }
}

@MainActor
final class FlowFrameTimer: FlowTimer {
    let work: @MainActor () -> Void
    var link: CADisplayLink?

    init(work: @escaping @MainActor () -> Void) {
        self.work = work
        let link = CADisplayLink(target: FlowFrameTarget(timer: self), selector: #selector(FlowFrameTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func cancel() {
        link?.invalidate()
        link = nil
    }
}

/// A display link holds its target: this one holds its timer weakly, and stops once the timer is gone.
@MainActor
final class FlowFrameTarget: NSObject {
    weak var timer: FlowFrameTimer?

    init(timer: FlowFrameTimer) {
        self.timer = timer
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let timer else {
            link.invalidate()
            return
        }
        timer.work()
    }
}
#endif
