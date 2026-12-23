import Foundation

/// What the conditions and texts of a flow read while it is shown: the values, and the facts of the
/// products the store returned.
package struct FlowScope: Sendable {
    /// Variables, group selections (by group id) and typed texts.
    package let values: [String: FlowValue]
    /// `nil`: the store was not asked, and every product counts as returned.
    package let products: [String: ProductFacts]?
    /// The locale prices are written in.
    package let locale: String

    package init(values: [String: FlowValue], products: [String: ProductFacts]?, locale: String) {
        self.values = values
        self.products = products
        self.locale = locale
    }

    package func isReturned(_ product: String) -> Bool {
        products == nil || products?[product] != nil
    }

    /// The product a reference names; `nil` for a group with no selection.
    package func product(_ ref: FlowProductRef) -> String? {
        switch ref {
        case .id(let id):
            return id
        case .selected(let group):
            return values[group]?.string
        }
    }

    package func arguments(of product: String) -> [String: FlowValue]? {
        guard let facts = products?[product] else { return nil }
        return facts.arguments { facts.formatted($0, locale: locale) }
    }

    package func holds(_ condition: FlowCondition) -> Bool {
        switch condition {
        case .all(let parts):
            return parts.allSatisfy(holds)
        case .any(let parts):
            return parts.contains(where: holds)
        case .compare(.variable(let name), let comparison):
            return Self.holds(comparison, for: values[name])
        case .compare(.fact(let ref, let name), let comparison):
            // A product the store did not return makes every comparison false, `ne` too.
            guard let id = product(ref), let fact = arguments(of: id)?[name] else { return false }
            return Self.holds(comparison, for: fact)
        case .unknown:
            return false
        }
    }

    /// Whether the element is drawn by its own rules, its ancestors left aside.
    package func draws(_ element: FlowElement) -> Bool {
        if case .product(let id, _, _, _, _) = element.kind, !isReturned(id) { return false }
        switch element.visible {
        case .always:
            return true
        case .never:
            return false
        case .when(let condition):
            return holds(condition)
        }
    }

    /// Whether the element is a tile its group's selection names.
    package func isChosen(_ element: FlowElement) -> Bool {
        guard let tile = element.tile else { return false }
        return values[tile.group] == .string(tile.value)
    }
}

private extension FlowScope {
    static func holds(_ comparison: FlowCondition.Operator, for value: FlowValue?) -> Bool {
        switch comparison {
        case .equals(let expected):
            return value == expected
        case .differs(let expected):
            return value != expected
        case .isIn(let members):
            return value.map(members.contains) ?? false
        }
    }
}
