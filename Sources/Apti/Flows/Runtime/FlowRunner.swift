import Foundation

/// How a presentation ended.
package enum FlowEnding: Sendable, Equatable {
    package enum Completion: String, Sendable {
        case next, purchase, restore
    }

    package enum Closing: String, Sendable {
        case closeButton = "close_button"
        case gesture
        case app
    }

    case completed(Completion)
    case closed(Closing)

    var name: String {
        switch self {
        case .completed(let way): return way.rawValue
        case .closed(let way): return way.rawValue
        }
    }
}

/// An event of the flow itself, with the properties that come from the flow.
package struct FlowEvent: Sendable, Equatable {
    enum Name: String, Sendable {
        case screenView = "screen_view"
        case paywallShown = "paywall_shown"
        case buttonTap = "button_tap"
        case flowCompleted = "flow_completed"
        case flowClosed = "flow_closed"
    }

    let name: Name
    let screen: String
    var properties: [String: FlowValue] = [:]
}

/// Where a presentation stands.
package struct FlowState: Sendable, Equatable {
    package internal(set) var screen: String
    /// The screens left by `go_to` and `next`, for `back`.
    package internal(set) var history: [String]
    package internal(set) var values: [String: FlowValue]
    package internal(set) var ended: FlowEnding?
    var hasShownPaywall: Bool
}

/// What a tap asks of the outside: the runner itself buys nothing and opens nothing.
package enum FlowRequest: Sendable, Equatable {
    /// The product as it was selected when the action ran; `nil` when the group had no selection.
    case purchase(product: String?)
    case restore
    /// A text key.
    case openURL(text: String)
}

/// Plays a flow: from the start screen and the defaults it applies taps and typing, and tells the
/// screen, the values, the events and how the flow ended. The rules are the reference runner's, and
/// the shared vectors check them.
package struct FlowRunner: Sendable {
    package let flow: FlowDocument
    /// The products the store returned; `nil`: it was not asked, and all count as returned.
    package internal(set) var products: [String: ProductFacts]?
    package internal(set) var state: FlowState
    var screenIndex: [String: Int]

    /// Arrives on the start screen. Its events are in `startEvents`.
    package init(flow: FlowDocument, products: [String: ProductFacts]?) {
        self.flow = flow
        self.products = products
        screenIndex = Dictionary(
            flow.screens.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        state = FlowState(
            screen: flow.start,
            history: [],
            values: Self.startValues(flow: flow, products: products),
            ended: nil,
            hasShownPaywall: false
        )
        startEvents = []
        startEvents = arrive(on: flow.start)
    }

    var startEvents: [FlowEvent]

    package func scope(locale: String = "en") -> FlowScope {
        FlowScope(values: state.values, products: products, locale: locale)
    }

    package var currentScreen: FlowDocument.Screen? {
        screenIndex[state.screen].map { flow.screens[$0] }
    }

    /// A tap on an element of the current screen, drawn with all its ancestors; anything else
    /// changes nothing. A tile is selected first, then the actions run in order, up to the one that
    /// ends the flow.
    package mutating func tap(_ elementId: String) -> (events: [FlowEvent], requests: [FlowRequest]) {
        guard state.ended == nil, let element = drawnElement(elementId) else { return ([], []) }
        if let tile = element.tile {
            state.values[tile.group] = .string(tile.value)
        }
        guard let first = element.onTap.first else { return ([], []) }
        var events = [FlowEvent(
            name: .buttonTap,
            screen: state.screen,
            properties: ["element": .string(element.id), "action": .string(first.name)]
        )]
        var requests: [FlowRequest] = []
        for action in element.onTap {
            events += run(action, requests: &requests)
            if state.ended != nil { break }
        }
        return (events, requests)
    }

    /// Typing into a drawn text input of the current screen: its variable, and no event.
    package mutating func input(_ elementId: String, text: String) {
        guard state.ended == nil, case .input(let input) = drawnElement(elementId)?.kind else { return }
        state.values[input.variable] = .string(text)
    }

    /// Ends the presentation, once.
    package mutating func end(_ ending: FlowEnding) -> [FlowEvent] {
        guard state.ended == nil else { return [] }
        state.ended = ending
        var properties: [String: FlowValue] = ["ended_by": .string(ending.name)]
        switch ending {
        case .completed:
            for (name, value) in answers { properties["var.\(name)"] = value }
            return [FlowEvent(name: .flowCompleted, screen: state.screen, properties: properties)]
        case .closed:
            return [FlowEvent(name: .flowClosed, screen: state.screen, properties: properties)]
        }
    }

    /// Products the store returned after the flow was shown: their tiles are drawn, a group with no
    /// selection takes its default, and the screen counts as the paywall shown if it had none.
    package mutating func take(products returned: [String: ProductFacts]) -> [FlowEvent] {
        guard state.ended == nil, let known = products else { return [] }
        let new = returned.filter { known[$0.key] == nil }
        guard !new.isEmpty else { return [] }
        products = known.merging(new) { old, _ in old }
        for (name, value) in Self.startValues(flow: flow, products: products) where state.values[name] == nil {
            state.values[name] = value
        }
        let scope = scope()
        guard !state.hasShownPaywall, let screen = currentScreen, screen.products.contains(where: scope.isReturned) else { return [] }
        state.hasShownPaywall = true
        return [FlowEvent(name: .paywallShown, screen: state.screen)]
    }

    /// Each declared variable and each option group that has a selection.
    package var answers: [String: FlowValue] {
        var answers = flow.variables
        for name in flow.variables.keys {
            if let value = state.values[name] { answers[name] = value }
        }
        for group in flow.groups where group.isOption {
            if let selection = state.values[group.id] { answers[group.id] = selection }
        }
        return answers
    }

    /// Whether the current screen draws an element that closes the flow: only then do the system's
    /// closing gestures work.
    package var drawsCloseAction: Bool {
        guard let screen = currentScreen else { return false }
        let scope = scope()
        func closes(_ element: FlowElement) -> Bool {
            guard scope.draws(element) else { return false }
            return element.onTap.contains(.close) || element.children.contains(where: closes)
        }
        return screen.children.contains(where: closes) || (screen.footer.map(closes) ?? false)
    }
}

private extension FlowRunner {
    /// The flow's variables, and for each group with a default tile its selection: the option's
    /// value, or the product when the store returned it, else the group's first returned product.
    static func startValues(flow: FlowDocument, products: [String: ProductFacts]?) -> [String: FlowValue] {
        let scope = FlowScope(values: [:], products: products, locale: "en")
        var values = flow.variables
        var defaults: [(group: String, element: FlowElement)] = []
        var firstReturned: [String: String] = [:]
        flow.forEachElement { element in
            switch element.kind {
            case .product(let id, let group, let isDefault, _, _):
                if isDefault { defaults.append((group, element)) }
                if firstReturned[group] == nil, scope.isReturned(id) { firstReturned[group] = id }
            case .option(_, let group, let isDefault, _, _):
                if isDefault { defaults.append((group, element)) }
            default:
                break
            }
        }
        for (group, element) in defaults where values[group] == nil {
            switch element.kind {
            case .option(let value, _, _, _, _):
                values[group] = .string(value)
            case .product(let id, _, _, _, _):
                values[group] = (scope.isReturned(id) ? id : firstReturned[group]).map(FlowValue.string)
            default:
                break
            }
        }
        return values
    }

    func drawnElement(_ id: String) -> FlowElement? {
        guard let screen = currentScreen else { return nil }
        let scope = scope()
        func search(_ element: FlowElement) -> FlowElement? {
            guard scope.draws(element) else { return nil }
            if element.id == id { return element }
            for child in element.children {
                if let found = search(child) { return found }
            }
            return nil
        }
        for child in screen.children {
            if let found = search(child) { return found }
        }
        return screen.footer.flatMap(search)
    }

    /// The screen's `screen_view`, then the presentation's one `paywall_shown` when the screen names
    /// a product the store returned.
    mutating func arrive(on id: String) -> [FlowEvent] {
        state.screen = id
        var events = [FlowEvent(name: .screenView, screen: id)]
        let scope = scope()
        if !state.hasShownPaywall, let screen = currentScreen, screen.products.contains(where: scope.isReturned) {
            state.hasShownPaywall = true
            events.append(FlowEvent(name: .paywallShown, screen: id))
        }
        return events
    }

    mutating func run(_ action: FlowAction, requests: inout [FlowRequest]) -> [FlowEvent] {
        switch action {
        case .select(let group, let value):
            // A product the store did not return cannot be selected.
            let isProduct = flow.groups.first { $0.id == group }?.isProduct ?? false
            if !isProduct || scope().isReturned(value) {
                state.values[group] = .string(value)
            }
        case .setVariable(let name, let value):
            state.values[name] = value
        case .goTo(let screen):
            guard screenIndex[screen] != nil else { break }
            state.history.append(state.screen)
            return arrive(on: screen)
        case .back:
            guard let previous = state.history.popLast() else { break }
            return arrive(on: previous)
        case .next:
            guard let index = screenIndex[state.screen], index + 1 < flow.screens.count else {
                return end(.completed(.next))
            }
            state.history.append(state.screen)
            return arrive(on: flow.screens[index + 1].id)
        case .close:
            return end(.closed(.closeButton))
        case .purchase(let ref):
            requests.append(.purchase(product: scope().product(ref)))
        case .restore:
            requests.append(.restore)
        case .openURL(let text):
            requests.append(.openURL(text: text))
        }
        return []
    }
}
