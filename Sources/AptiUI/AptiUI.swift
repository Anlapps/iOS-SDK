import Apti
import Foundation

/// Shows the flows made in the apti console: onboardings, quizzes and paywalls.
///
/// 1. `Apti.getPlacement` says what a placement shows this user.
/// 2. `AptiUI.getFlowConfiguration` gets the flow ready: its products and first pictures.
/// 3. `AptiUI.flowController`, or `AptiFlowView` in SwiftUI, shows it. The flow's events, the
///    purchases and their events need no code.
public enum AptiUI {}

#if canImport(UIKit)
import UIKit

extension AptiUI {
    /// A flow ready to be shown. Every show is made of it anew, from the first screen.
    public struct FlowConfiguration: Sendable, Identifiable {
        public let id = UUID()
        public let placement: Apti.Placement
        /// The language the flow is shown in: the closest it has to the one asked for.
        public let locale: String
        /// The products the App Store returned, by id.
        public let products: [String: Apti.Product]
        let flow: Apti.Flow
        let media: FlowMedia
        let handler: (any Apti.PurchaseHandler)?
        let services: FlowServices

        /// The products of the flow the App Store did not return. Their tiles are not drawn.
        public var missingProductIds: [String] {
            flow.productIds.filter { products[$0] == nil }
        }
    }

    /// How a flow ended.
    public enum FlowResult: Sendable, Equatable {
        public enum Completion: Sendable {
            /// The last screen was passed.
            case next
            /// Bought in the flow.
            case purchase
            /// A restore gave access.
            case restore
        }

        public enum Closing: Sendable {
            /// The flow's own close button.
            case closeButton
            /// A system gesture.
            case gesture
            /// The app took the flow away.
            case app
        }

        case completed(Completion, answers: [String: Apti.AttributeValue])
        case closed(Closing, answers: [String: Apti.AttributeValue])

        /// What the user entered and chose up to the end: the flow's variables and the choices made, by name.
        public var answers: [String: Apti.AttributeValue] {
            switch self {
            case .completed(_, let answers), .closed(_, let answers): return answers
            }
        }
    }

    /// An event of the flow, already on its way to the apti server: for the app's own analytics.
    public struct FlowEvent: Sendable, Equatable {
        public let name: String
        /// The id of the screen it is about.
        public let screen: String?
        public let properties: [String: Apti.AttributeValue]
    }

    /// Gets a placement's flow ready: asks the App Store for its products and loads its first pictures.
    /// - Parameters:
    ///   - locale: the language to show, such as `pt-BR`; `nil` is the device's.
    ///   - loadTimeout: how long to wait for the App Store; `nil` takes the app's setting in the console.
    ///   - purchaseHandler: the app's own way to buy and restore, for example through another
    ///     purchase SDK. Needed unless the SDK buys itself (`Apti.PurchaseMode.sdk`).
    /// - Throws: `Apti.FlowError.noFlow` when the placement shows something else.
    @MainActor
    public static func getFlowConfiguration(
        for placement: Apti.Placement, locale: String? = nil, loadTimeout: TimeInterval? = nil,
        purchaseHandler: (any Apti.PurchaseHandler)? = nil
    ) async throws(Apti.FlowError) -> FlowConfiguration {
        guard let services = Apti.flowServices else { throw .notActivated }
        guard case .flow(let flow) = placement.content else { throw .noFlow }
        let document = flow.bundle.flow
        let media = FlowMedia { hash in await services.file(hash, of: flow) }
        async let products = services.products(flow.productIds, timeout: loadTimeout)
        // Pictures already on the device are there from the first moment; the others come later.
        let first = document.screen(document.start)?.pictures ?? []
        _ = await firstResult(within: Self.pictureWait) { await media.wait(for: first) }
        document.pictures(oneTapFrom: document.start).forEach(media.load)
        let asked = locale ?? LocaleTag.device(preferred: Locale.preferredLanguages, offered: document.translatedLocales)
        return FlowConfiguration(
            placement: placement, locale: document.shownLocale(for: asked), products: await products, flow: flow, media: media,
            handler: purchaseHandler, services: services
        )
    }

    /// A view controller that shows the flow over the whole screen: `present` it.
    @MainActor
    public static func flowController(
        with configuration: FlowConfiguration, delegate: (any AptiFlowControllerDelegate)? = nil
    ) -> AptiFlowController {
        AptiFlowController(configuration: configuration, delegate: delegate)
    }
}

private extension AptiUI {
    static let pictureWait: TimeInterval = 0.4
}

extension FlowDocument.Screen {
    /// The pictures of the screen, the posters of its videos among them.
    var pictures: Set<String> {
        var hashes = Set<String>()
        func add(_ fill: [FlowFill]) {
            for layer in fill {
                switch layer {
                case .image(let asset, _): hashes.insert(asset)
                case .video(_, let poster, _): hashes.insert(poster)
                case .color, .gradient: break
                }
            }
        }
        add(fill)
        forEachElement { element in
            add(element.fill ?? [])
            add(element.selected?.fill ?? [])
            if case .image(let asset, _) = element.kind { hashes.insert(asset) }
        }
        return hashes
    }
}

extension FlowDocument {
    /// The pictures of the screens one tap away from `id`: those its elements go to, and the next
    /// one when an element goes on. They are read while `id` is shown, so the next screen opens
    /// with them, a video's poster among them.
    func pictures(oneTapFrom id: String) -> Set<String> {
        guard let index = screens.firstIndex(where: { $0.id == id }) else { return [] }
        var targets: [String] = []
        var goesOn = false
        screens[index].forEachElement { element in
            for action in element.onTap {
                switch action {
                case .goTo(let screen): targets.append(screen)
                case .next: goesOn = true
                default: break
                }
            }
        }
        if goesOn, index + 1 < screens.count { targets.append(screens[index + 1].id) }
        return targets.compactMap(screen).reduce(into: []) { $0.formUnion($1.pictures) }
    }
}
#endif
