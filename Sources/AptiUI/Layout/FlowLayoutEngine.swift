import Apti
import Foundation

/// The sizes only the platform knows.
protocol FlowMeasuring {
    /// - Parameter width: where lines break; `nil`: only at the text's own breaks.
    func size(of text: FlowTextBlock, width: Double?) -> CGSize
    /// The longest piece of the text that cannot be broken.
    func minimumWidth(of text: FlowTextBlock) -> Double
    func size(of input: FlowInputBlock) -> CGSize
    /// The image's own size, one point per pixel; `nil` until it is loaded.
    func size(ofImage asset: String) -> CGSize?
}

/// Lays a screen out by the rules of the flow schema: CSS's flex boxes that never wrap, with
/// negative margins, absolute and fixed elements and carousels. Works from the start side; a
/// right-to-left layout is mirrored at the end. Pure, so the frames can be checked against the web
/// renderer's.
final class FlowLayoutEngine {
    let measuring: any FlowMeasuring
    /// A stretched row lays its children out twice; without the memory, a deep tree many times.
    var heights: [HeightKey: Double] = [:]
    var widths: [String: (min: Double, max: Double)] = [:]

    init(measuring: any FlowMeasuring) {
        self.measuring = measuring
    }

    func layout(_ screen: FlowScreenNode, in window: CGSize, insets: FlowInsets, isRightToLeft: Bool) -> FlowScreenGeometry {
        let inset = screen.usesSafeArea ? insets : .zero
        let inner = Double(window.width) - inset.left - inset.right

        // The footer is as tall as it is, the body takes the rest.
        var footer: FlowPlaced?
        var footerHeight = 0.0
        if let node = screen.footer {
            let width: Double
            if case .fixed(let points) = node.width { width = points } else {
                width = max(inner - node.margin.start - node.margin.end, 0)
            }
            var placed = place(node, width: width, height: fixedHeight(node))
            // A negative margin takes the room of the footer, never of the inset under it.
            footerHeight = max(node.margin.top + Double(placed.frame.height) + node.margin.bottom, 0) + inset.bottom
            placed.frame.origin = CGPoint(x: node.margin.start, y: Double(window.height) - footerHeight + node.margin.top)
            footer = placed
        }

        let viewport = CGRect(x: 0, y: 0, width: Double(window.width), height: max(Double(window.height) - footerHeight, 0))
        let below = screen.footer == nil ? inset.bottom : 0
        let least = max(Double(viewport.height) - inset.top - below, 0)
        var body = place(screen.body, width: inner, height: nil, minHeight: least)

        // From the safe area's edges; the layer itself is not scrolled.
        let layer = CGSize(width: inner, height: max(Double(window.height) - inset.top - inset.bottom, 0))
        var fixed = Self.drawingOrder(screen.fixed.map { node in
            placeOutside(node, in: layer, origin: .zero, isPercent: true) { _ in .zero }
        })

        if isRightToLeft {
            body = Self.mirrored(body)
            fixed = fixed.map { Self.mirrored($0, in: Double(layer.width)) }
            footer = footer.map { Self.mirrored($0, in: inner) }
        }
        body.frame.origin = CGPoint(x: inset.left, y: inset.top)
        footer?.frame.origin.x += inset.left
        fixed = fixed.map { placed in
            var placed = placed
            placed.frame = placed.frame.offsetBy(dx: inset.left, dy: inset.top)
            return placed
        }
        return FlowScreenGeometry(
            screen: screen, bodyViewport: viewport,
            bodyContent: CGSize(width: Double(viewport.width), height: inset.top + Double(body.frame.height) + below),
            body: body, footer: footer, fixed: fixed
        )
    }
}

extension FlowLayoutEngine {
    struct HeightKey: Hashable {
        let id: String
        let width: Double
    }
}

// MARK: - Boxes

private extension FlowLayoutEngine {
    static func horizontalFrame(_ node: FlowNode) -> Double {
        node.padding.start + node.padding.end + 2 * node.borderWidth
    }

    static func verticalFrame(_ node: FlowNode) -> Double {
        node.padding.top + node.padding.bottom + 2 * node.borderWidth
    }

    /// A carousel that scrolls by itself or has dots, and has no width of its own, is as wide as its
    /// place: a box for its slides to move in.
    static func takesWholeWidth(_ node: FlowNode) -> Bool {
        guard case .carousel(let carousel) = node.content else { return false }
        return carousel.isPaged && node.width == .hug
    }

    /// A fixed height is the whole element's, its border and padding in it, never less than them.
    func fixedHeight(_ node: FlowNode) -> Double? {
        guard case .fixed(let points) = node.height else { return nil }
        return max(points, Self.verticalFrame(node))
    }

    /// The room a carousel's dots take under its slides: their padding and their size.
    static func dotsHeight(_ node: FlowNode) -> Double {
        guard case .carousel(let carousel) = node.content else { return 0 }
        return carousel.dots?.height ?? 0
    }

    static func isInFlow(_ node: FlowNode) -> Bool {
        if case .relative = node.position { return true }
        return false
    }

    /// The element at a known width, with its corner at zero. A `nil` height is the content's own,
    /// at least `minHeight`.
    func place(_ node: FlowNode, width: Double, height: Double?, minHeight: Double = 0) -> FlowPlaced {
        let width = max(width, Self.horizontalFrame(node))
        let innerWidth = width - Self.horizontalFrame(node)
        switch node.content {
        case .stack(let layout):
            return placeStack(node, layout: layout, width: width, height: height, minHeight: minHeight)
        case .carousel(let carousel):
            return placeCarousel(node, carousel: carousel, width: width, height: height)
        case .icon(_, let size, _):
            return FlowPlaced(node: node, frame: CGRect(x: 0, y: 0, width: width, height: max(height ?? size, Self.verticalFrame(node))))
        case .text, .image, .input:
            let own = height ?? leafHeight(node, innerWidth: innerWidth) + Self.verticalFrame(node)
            return FlowPlaced(node: node, frame: CGRect(x: 0, y: 0, width: width, height: max(own, Self.verticalFrame(node))))
        }
    }

    func leafHeight(_ node: FlowNode, innerWidth: Double) -> Double {
        switch node.content {
        case .text(let text):
            return Double(measuring.size(of: text, width: innerWidth).height)
        case .image(let asset, _):
            guard let size = measuring.size(ofImage: asset), size.width > 0 else { return 0 }
            return innerWidth * Double(size.height) / Double(size.width)
        case .input(let input):
            return Double(measuring.size(of: input).height)
        case .icon, .stack, .carousel:
            return 0
        }
    }

    /// The height of the element's own content at a width.
    func contentHeight(_ node: FlowNode, width: Double) -> Double {
        let key = HeightKey(id: node.id, width: width)
        if let known = heights[key] { return known }
        let height = Double(place(node, width: width, height: nil).frame.height)
        heights[key] = height
        return height
    }

    /// The narrowest and the widest the element is by its content, border and padding included.
    func contentWidths(_ node: FlowNode) -> (min: Double, max: Double) {
        if let known = widths[node.id] { return known }
        let frame = Self.horizontalFrame(node)
        var least = 0.0
        var most = 0.0
        switch node.content {
        case .stack(let layout):
            let children = node.children.filter(Self.isInFlow)
            for child in children {
                let own = outerWidths(child)
                if layout.direction == .horizontal {
                    least += own.min
                    most += own.max
                } else {
                    least = max(least, own.min)
                    most = max(most, own.max)
                }
            }
            if layout.direction == .horizontal, case .points(let gap) = layout.gap, children.count > 1 {
                least += gap * Double(children.count - 1)
                most += gap * Double(children.count - 1)
            }
        case .text(let text):
            most = Double(measuring.size(of: text, width: nil).width)
            least = min(measuring.minimumWidth(of: text), most)
        case .image(let asset, _):
            most = imageWidth(asset, height: fixedHeight(node).map { $0 - Self.verticalFrame(node) })
            least = most
        case .icon(_, let size, _):
            // Its size is the whole box, padding included.
            let width = max(size, frame)
            widths[node.id] = (width, width)
            return (width, width)
        case .input(let input):
            most = Double(measuring.size(of: input).width)
            least = most
        case .carousel(let carousel):
            // One that scrolls by itself or has dots is as wide as its place lets it be, never its
            // slides: by itself, as its row of dots.
            // Else its slides side by side; slides that fill it may be as narrow as their content.
            if !carousel.isPaged {
                let gaps = carousel.gap * Double(max(node.children.count - 1, 0))
                most = slideWidths(node, carousel, inner: nil).reduce(0, +) + gaps
                least = carousel.slideWidth == .fill ? slideWidths(node, carousel, inner: nil, narrowest: true).reduce(0, +) + gaps : most
            } else if let dots = carousel.dots, !node.children.isEmpty {
                most = Double(node.children.count) * dots.size + Double(node.children.count - 1) * dots.gap
                least = most
            }
        }
        let result = (min: max(least, 0) + frame, max: max(most, 0) + frame)
        widths[node.id] = result
        return result
    }

    /// The widths the element takes in its stack: a fixed one is what it says.
    func outerWidths(_ node: FlowNode) -> (min: Double, max: Double) {
        let margin = node.margin.start + node.margin.end
        if case .fixed(let points) = node.width {
            let width = max(points, Self.horizontalFrame(node))
            return (width + margin, width + margin)
        }
        let own = contentWidths(node)
        return (own.min + margin, own.max + margin)
    }

    func imageWidth(_ asset: String, height: Double?) -> Double {
        guard let size = measuring.size(ofImage: asset), size.height > 0 else { return 0 }
        return height.map { $0 * Double(size.width) / Double(size.height) } ?? Double(size.width)
    }

    /// The content's width held between its narrowest and the room there is.
    func fittedWidth(_ node: FlowNode, available: Double) -> Double {
        let own = contentWidths(node)
        return max(own.min, min(own.max, available))
    }
}

// MARK: - Stacks

private extension FlowLayoutEngine {
    func placeStack(_ node: FlowNode, layout: FlowLayout, width: Double, height: Double?, minHeight: Double) -> FlowPlaced {
        let innerWidth = width - Self.horizontalFrame(node)
        let origin = CGPoint(x: node.borderWidth + node.padding.start, y: node.borderWidth + node.padding.top)
        let flow = node.children.filter(Self.isInFlow)
        let innerHeight = height.map { max($0 - Self.verticalFrame(node), 0) }
        let least = max(minHeight - Self.verticalFrame(node), 0)

        var placed: [FlowPlaced]
        let contentHeight: Double
        switch layout.direction {
        case .vertical:
            (placed, contentHeight) = column(flow, layout: layout, width: innerWidth, height: innerHeight, minHeight: least)
        case .horizontal:
            (placed, contentHeight) = row(flow, layout: layout, width: innerWidth, height: innerHeight, minHeight: least)
        }
        for index in placed.indices {
            placed[index].frame = placed[index].frame.offsetBy(dx: origin.x, dy: origin.y)
        }
        let frame = CGRect(x: 0, y: 0, width: width, height: contentHeight + Self.verticalFrame(node))

        // The others stand in the box inside the border, back in their place among the siblings.
        let box = CGSize(width: Double(frame.width) - 2 * node.borderWidth, height: Double(frame.height) - 2 * node.borderWidth)
        let inside = CGRect(origin: origin, size: CGSize(width: innerWidth, height: contentHeight))
        var inFlow = placed.makeIterator()
        let children = node.children.compactMap { child -> FlowPlaced? in
            if Self.isInFlow(child) { return inFlow.next() }
            let isStretched = (layout.direction == .vertical ? child.width : child.height) == .fill
            return placeOutside(
                child, in: box, origin: CGPoint(x: node.borderWidth, y: node.borderWidth), isPercent: false, isStretched: isStretched
            ) { size in
                Self.resting(size, child: child, layout: layout, inside: inside, border: node.borderWidth)
            }
        }
        return FlowPlaced(node: node, frame: frame, children: Self.drawingOrder(children))
    }

    /// Where an absolute child without an offset on an axis stands: where the stack would put it alone.
    static func resting(_ size: CGSize, child: FlowNode, layout: FlowLayout, inside: CGRect, border: Double) -> CGPoint {
        // `between` puts a lone child at the start of the main axis.
        let isBetween = layout.gap == .between
        // Neither does the alignment move what fills the stack across.
        let isAcross = layout.direction == .vertical ? child.width == .fill : child.height == .fill
        let horizontal = (layout.direction == .vertical ? isAcross : isBetween) ? .start : layout.alignH
        let vertical = (layout.direction == .horizontal ? isAcross : isBetween) ? .start : layout.alignV
        let freeX = Double(inside.width) - Double(size.width) - child.margin.start - child.margin.end
        let freeY = Double(inside.height) - Double(size.height) - child.margin.top - child.margin.bottom
        return CGPoint(
            x: Double(inside.minX) - border + freeX * horizontal.share, y: Double(inside.minY) - border + freeY * vertical.share
        )
    }

    /// Children one under another. The result is the children in the content box, and its height.
    func column(
        _ children: [FlowNode], layout: FlowLayout, width: Double, height: Double?, minHeight: Double
    ) -> ([FlowPlaced], Double) {
        // Across: `fill` is the whole width, `hug` its content held to the room.
        let childWidths = children.map { child -> Double in
            let room = width - child.margin.start - child.margin.end
            switch child.width {
            case .fixed(let points):
                return max(points, Self.horizontalFrame(child))
            case .fill:
                if case .icon = child.content { return contentWidths(child).max }
                return max(room, Self.horizontalFrame(child))
            case .hug:
                if Self.takesWholeWidth(child) { return width }
                if case .image(let asset, _) = child.content, let fixed = fixedHeight(child) {
                    return imageWidth(asset, height: fixed - Self.verticalFrame(child)) + Self.horizontalFrame(child)
                }
                return fittedWidth(child, available: room)
            }
        }
        // Along: `fill` starts from its border and padding, and shares what the others leave.
        var childHeights = zip(children, childWidths).map { child, width -> Double in
            if let fixed = fixedHeight(child) { return fixed }
            return child.height == .fill ? Self.verticalFrame(child) : contentHeight(child, width: width)
        }
        let margins = children.reduce(0) { $0 + $1.margin.top + $1.margin.bottom }
        let gaps = layout.points * Double(max(children.count - 1, 0))
        let taken = childHeights.reduce(0, +) + margins + gaps
        let total = height ?? max(taken, minHeight)
        var free = total - taken
        share(&free, among: &childHeights) { children[$0].height == .fill }

        let spacing = Spacing(layout: layout, align: layout.alignV, free: free, count: children.count)
        var y = spacing.lead
        var placed: [FlowPlaced] = []
        for (index, child) in children.enumerated() {
            var childWidth = childWidths[index]
            if case .image(let asset, _) = child.content, child.width == .hug, child.height == .fill {
                childWidth = imageWidth(asset, height: childHeights[index] - Self.verticalFrame(child)) + Self.horizontalFrame(child)
            }
            // The height of `hug` is told by no one: what is inside must not take it for given.
            var box = place(child, width: childWidth, height: child.height == .hug ? nil : childHeights[index])
            let room = width - Double(box.frame.width) - child.margin.start - child.margin.end
            y += child.margin.top
            let share = child.width == .fill ? 0 : layout.alignH.share
            box.frame.origin = CGPoint(x: child.margin.start + room * share, y: y)
            y += Double(box.frame.height) + child.margin.bottom + spacing.gap
            placed.append(box)
        }
        return (placed, total)
    }

    /// Children side by side from the start.
    func row(
        _ children: [FlowNode], layout: FlowLayout, width: Double, height: Double?, minHeight: Double
    ) -> ([FlowPlaced], Double) {
        var childWidths = children.map { child -> Double in
            switch child.width {
            case .fixed(let points):
                return max(points, Self.horizontalFrame(child))
            case .fill:
                return Self.horizontalFrame(child)
            case .hug:
                if Self.takesWholeWidth(child) { return width }
                if case .image(let asset, _) = child.content, child.height == .fill, let height {
                    let inner = height - child.margin.top - child.margin.bottom - Self.verticalFrame(child)
                    return imageWidth(asset, height: max(inner, 0)) + Self.horizontalFrame(child)
                }
                return contentWidths(child).max
            }
        }
        let margins = children.reduce(0) { $0 + $1.margin.start + $1.margin.end }
        let gaps = layout.points * Double(max(children.count - 1, 0))
        var free = width - childWidths.reduce(0, +) - margins - gaps
        share(&free, among: &childWidths) { children[$0].width == .fill }

        let natural = zip(children, childWidths).map { child, width in
            fixedHeight(child) ?? contentHeight(child, width: width)
        }
        let line = zip(children, natural).map { $1 + $0.margin.top + $0.margin.bottom }.max() ?? 0
        let total = height ?? max(line, minHeight)

        let spacing = Spacing(layout: layout, align: layout.alignH, free: free, count: children.count)
        var x = spacing.lead
        var placed: [FlowPlaced] = []
        for (index, child) in children.enumerated() {
            var childHeight = fixedHeight(child)
            if child.height == .fill {
                if case .icon = child.content {} else {
                    childHeight = max(total - child.margin.top - child.margin.bottom, Self.verticalFrame(child))
                }
            }
            var box = place(child, width: childWidths[index], height: childHeight)
            let room = total - Double(box.frame.height) - child.margin.top - child.margin.bottom
            x += child.margin.start
            let share = child.height == .fill ? 0 : layout.alignV.share
            box.frame.origin = CGPoint(x: x, y: child.margin.top + room * share)
            x += Double(box.frame.width) + child.margin.end + spacing.gap
            placed.append(box)
        }
        return (placed, total)
    }

    /// Gives the free room to the `fill` children, the same to each. What is missing is taken from no one.
    func share(_ free: inout Double, among sizes: inout [Double], isFill: (Int) -> Bool) {
        let filling = sizes.indices.filter(isFill)
        guard !filling.isEmpty, free > 0 else { return }
        for index in filling { sizes[index] += free / Double(filling.count) }
        free = 0
    }

    struct Spacing {
        let lead: Double
        let gap: Double

        init(layout: FlowLayout, align: FlowAlignment, free: Double, count: Int) {
            switch layout.gap {
            case .points(let points):
                lead = free * align.share
                gap = points
            case .between:
                lead = 0
                gap = count > 1 ? max(free, 0) / Double(count - 1) : 0
            }
        }
    }
}

// MARK: - Outside the flow

private extension FlowLayoutEngine {
    /// An absolute or fixed element in the box it is measured from.
    /// - Parameters:
    ///   - isPercent: `fill` is the whole box, as for a `fixed` element.
    ///   - isStretched: it is `fill` across its stack: a picture then takes the height between two offsets.
    ///   - resting: its corner in the box on an axis with no offset, by its size.
    func placeOutside(
        _ node: FlowNode, in box: CGSize, origin: CGPoint, isPercent: Bool, isStretched: Bool = false,
        resting: (CGSize) -> CGPoint
    ) -> FlowPlaced {
        let offsets: FlowPosition.Offsets?
        switch node.position {
        case .relative: offsets = nil
        case .absolute(let own), .fixed(let own): offsets = own
        }
        let margin = node.margin
        let room = Double(box.width) - (offsets?.start ?? 0) - (offsets?.end ?? 0) - margin.start - margin.end
        let roomDown = Double(box.height) - (offsets?.top ?? 0) - (offsets?.bottom ?? 0) - margin.top - margin.bottom
        // An image and an icon keep their own size between two offsets.
        var isReplaced = false
        switch node.content {
        case .image, .icon, .input: isReplaced = true
        case .stack, .text, .carousel: break
        }
        var isIcon = false
        if case .icon = node.content { isIcon = true }

        var height = fixedHeight(node)
        if height == nil {
            if isPercent, node.height == .fill {
                height = Double(box.height)
            } else if !isReplaced || (isStretched && !isIcon), offsets?.top != nil, offsets?.bottom != nil {
                height = max(roomDown, Self.verticalFrame(node))
            }
        }
        let width: Double
        if case .fixed(let points) = node.width {
            width = points
        } else if (isPercent && node.width == .fill) || Self.takesWholeWidth(node) {
            width = Double(box.width)
        } else if !isReplaced, offsets?.start != nil, offsets?.end != nil {
            width = max(room, Self.horizontalFrame(node))
        } else if case .image(let asset, _) = node.content {
            width = imageWidth(asset, height: height.map { $0 - Self.verticalFrame(node) }) + Self.horizontalFrame(node)
        } else {
            width = fittedWidth(node, available: room)
        }

        var placed = place(node, width: width, height: height)
        let rest = resting(placed.frame.size)
        let x: Double
        if let start = offsets?.start {
            x = start + margin.start
        } else if let end = offsets?.end {
            x = Double(box.width) - end - margin.end - Double(placed.frame.width)
        } else {
            x = Double(rest.x) + margin.start
        }
        let y: Double
        if let top = offsets?.top {
            y = top + margin.top
        } else if let bottom = offsets?.bottom {
            y = Double(box.height) - bottom - margin.bottom - Double(placed.frame.height)
        } else {
            y = Double(rest.y) + margin.top
        }
        placed.frame.origin = CGPoint(x: Double(origin.x) + x, y: Double(origin.y) + y)
        return placed
    }

    // MARK: Carousels

    /// - Parameters:
    ///   - inner: the room inside the carousel; a slide that fills is as wide.
    ///   - narrowest: a slide without a width of its own is as narrow as its content can be.
    func slideWidths(_ node: FlowNode, _ carousel: FlowElement.Carousel, inner: Double?, narrowest: Bool = false) -> [Double] {
        node.children.map { child in
            if case .fixed(let points) = carousel.slideWidth { return points }
            if carousel.slideWidth == .fill, let inner { return inner }
            // A picture as tall as its slide keeps its proportions: a strip of logos.
            if case .image(let asset, _) = child.content, child.height == .fill, case .fixed(let points) = carousel.slideHeight {
                if case .fixed = child.width { return outerWidths(child).max }
                let width = imageWidth(asset, height: max(points - Self.verticalFrame(child), 0))
                return width + Self.horizontalFrame(child) + child.margin.start + child.margin.end
            }
            // A picture that fills its slide may be as narrow as its border and padding.
            if narrowest, case .image = child.content, child.width == .fill {
                return max(Self.horizontalFrame(child) + child.margin.start + child.margin.end, 0)
            }
            // A slide is never narrower than nothing, whatever the margins of what is in it.
            return max(narrowest ? outerWidths(child).min : outerWidths(child).max, 0)
        }
    }

    /// The strip of slides, as tall as the tallest one, and the row of dots under it: one column at
    /// the top of the carousel. Slides that fill take the carousel's height but the dots'; what does
    /// not fit goes past the carousel's edge, as in any box. Without a height of its own it is the column.
    func placeCarousel(_ node: FlowNode, carousel: FlowElement.Carousel, width: Double, height: Double?) -> FlowPlaced {
        let slideWidths = slideWidths(node, carousel, inner: max(width - Self.horizontalFrame(node), 0))
        let room = height.map { max($0 - Self.verticalFrame(node) - Self.dotsHeight(node), 0) }
        let natural = zip(node.children, slideWidths).map { child, width -> Double in
            if case .fixed(let points) = carousel.slideHeight { return points }
            if carousel.slideHeight == .fill, let room { return room }
            let inner = childWidth(child, inSlide: width)
            return max((fixedHeight(child) ?? contentHeight(child, width: inner)) + child.margin.top + child.margin.bottom, 0)
        }
        let trackHeight = max(natural.max() ?? 0, 0)
        var x = 0.0
        var slides: [(frame: CGRect, child: FlowPlaced)] = []
        for (index, child) in node.children.enumerated() {
            var slideHeight = trackHeight
            if case .fixed(let points) = carousel.slideHeight { slideHeight = points }
            if carousel.slideHeight == .fill, let room { slideHeight = room }
            let slide = CGRect(x: x, y: 0, width: slideWidths[index], height: slideHeight)
            let height = fixedHeight(child) ?? (child.height == .fill ? slideHeight : nil)
            var width = childWidth(child, inSlide: slideWidths[index])
            // A picture of a known height in a slide without a width of its own keeps its proportions.
            let isFree = child.width == .hug || (child.width == .fill && carousel.slideWidth == .hug)
            if case .image(let asset, _) = child.content, isFree, let height {
                width = imageWidth(asset, height: max(height - Self.verticalFrame(child), 0)) + Self.horizontalFrame(child)
            }
            var box = place(child, width: width, height: height)
            box.frame.origin = CGPoint(x: child.margin.start, y: child.margin.top)
            slides.append((slide, box))
            x += slideWidths[index] + carousel.gap
        }
        let trackWidth = max(x - (node.children.isEmpty ? 0 : carousel.gap), 0)
        let own = height ?? trackHeight + Self.verticalFrame(node) + Self.dotsHeight(node)
        return FlowPlaced(
            node: node, frame: CGRect(x: 0, y: 0, width: width, height: own),
            track: FlowTrack(
                frame: CGRect(
                    x: node.borderWidth + node.padding.start, y: node.borderWidth + node.padding.top,
                    width: trackWidth, height: trackHeight
                ),
                slides: slides
            )
        )
    }

    /// In a slide there is no stack: `fill` is the slide, and a box or a text without a width fills it too.
    func childWidth(_ child: FlowNode, inSlide width: Double) -> Double {
        switch child.width {
        case .fixed(let points):
            return points
        case .fill:
            return width
        case .hug:
            if Self.takesWholeWidth(child) { return width }
            switch child.content {
            case .image, .icon, .input: return contentWidths(child).max
            case .stack, .text, .carousel: return max(width - child.margin.start - child.margin.end, 0)
            }
        }
    }

    // MARK: Order and direction

    /// Later siblings over earlier ones, and a higher `z` over a lower one.
    static func drawingOrder(_ placed: [FlowPlaced]) -> [FlowPlaced] {
        placed.enumerated()
            .sorted { ($0.element.node.z, $0.offset) < ($1.element.node.z, $1.offset) }
            .map(\.element)
    }

    static func mirrored(_ placed: FlowPlaced, in width: Double) -> FlowPlaced {
        var placed = mirrored(placed)
        placed.frame.origin.x = width - placed.frame.maxX
        return placed
    }

    /// What is inside the element, from the other side.
    static func mirrored(_ placed: FlowPlaced) -> FlowPlaced {
        var result = placed
        result.children = placed.children.map { mirrored($0, in: Double(placed.frame.width)) }
        if var track = placed.track {
            track.slides = track.slides.map { slide in
                var frame = slide.frame
                frame.origin.x = track.frame.width - frame.maxX
                return (frame, mirrored(slide.child, in: Double(frame.width)))
            }
            track.frame.origin.x = placed.frame.width - track.frame.maxX
            result.track = track
        }
        return result
    }
}

private extension FlowAlignment {
    /// The part of the free room before the children. Without room the children stand out on both
    /// sides, or before the start.
    var share: Double {
        switch self {
        case .start: return 0
        case .center: return 0.5
        case .end: return 1
        }
    }
}

private extension FlowLayout {
    var points: Double {
        if case .points(let points) = gap { return points }
        return 0
    }
}

extension FlowElement.Carousel {
    /// It turns by itself or shows its dots: it is a box its slides move in, and settles on a slide.
    var isPaged: Bool { autoScroll != nil || dots != nil }
}
