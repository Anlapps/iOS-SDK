#if canImport(UIKit)
import Apti
import SwiftUI

/// A flow in SwiftUI, over the whole room it is given. `View.aptiFlow` presents it over the screen.
public struct AptiFlowView: View {
    let configuration: AptiUI.FlowConfiguration
    let handlers: FlowHandlers

    /// - Parameters:
    ///   - onEvent: an event of the flow, already on its way to the apti server.
    ///   - onOpenURL: a link of the flow; `nil` opens it in the browser.
    ///   - onFinish: the flow is over: take the view away.
    public init(
        _ configuration: AptiUI.FlowConfiguration,
        onEvent: ((AptiUI.FlowEvent) -> Void)? = nil,
        onPurchase: ((Apti.Product, Apti.PurchaseOutcome) -> Void)? = nil,
        onRestore: ((Apti.RestoreOutcome) -> Void)? = nil,
        onOpenURL: ((URL) -> Void)? = nil,
        onFinish: @escaping (AptiUI.FlowResult) -> Void
    ) {
        self.configuration = configuration
        handlers = FlowHandlers(onEvent: onEvent, onPurchase: onPurchase, onRestore: onRestore, onOpenURL: onOpenURL, onFinish: onFinish)
    }

    public var body: some View {
        FlowControllerView(configuration: configuration, handlers: handlers)
            .ignoresSafeArea()
            .id(configuration.id)
    }
}

extension View {
    /// Presents a flow over the whole screen while there is one, and sets it to `nil` when the flow is over.
    public func aptiFlow(
        _ configuration: Binding<AptiUI.FlowConfiguration?>,
        onEvent: ((AptiUI.FlowEvent) -> Void)? = nil,
        onPurchase: ((Apti.Product, Apti.PurchaseOutcome) -> Void)? = nil,
        onRestore: ((Apti.RestoreOutcome) -> Void)? = nil,
        onOpenURL: ((URL) -> Void)? = nil,
        onFinish: ((AptiUI.FlowResult) -> Void)? = nil
    ) -> some View {
        fullScreenCover(item: configuration) { shown in
            AptiFlowView(shown, onEvent: onEvent, onPurchase: onPurchase, onRestore: onRestore, onOpenURL: onOpenURL) { result in
                if configuration.wrappedValue?.id == shown.id { configuration.wrappedValue = nil }
                onFinish?(result)
            }
        }
    }
}

struct FlowHandlers {
    let onEvent: ((AptiUI.FlowEvent) -> Void)?
    let onPurchase: ((Apti.Product, Apti.PurchaseOutcome) -> Void)?
    let onRestore: ((Apti.RestoreOutcome) -> Void)?
    let onOpenURL: ((URL) -> Void)?
    let onFinish: (AptiUI.FlowResult) -> Void
}

struct FlowControllerView: UIViewControllerRepresentable {
    let configuration: AptiUI.FlowConfiguration
    let handlers: FlowHandlers

    func makeCoordinator() -> FlowHandlerDelegate {
        FlowHandlerDelegate(handlers: handlers)
    }

    func makeUIViewController(context: Context) -> AptiFlowController {
        AptiUI.flowController(with: configuration, delegate: context.coordinator)
    }

    func updateUIViewController(_ controller: AptiFlowController, context: Context) {
        context.coordinator.handlers = handlers
    }

    static func dismantleUIViewController(_ controller: AptiFlowController, coordinator: FlowHandlerDelegate) {
        controller.end()
    }
}

final class FlowHandlerDelegate: AptiFlowControllerDelegate {
    var handlers: FlowHandlers

    init(handlers: FlowHandlers) {
        self.handlers = handlers
    }

    func flowController(_ controller: AptiFlowController, didSend event: AptiUI.FlowEvent) {
        handlers.onEvent?(event)
    }

    func flowController(_ controller: AptiFlowController, didFinishPurchase product: Apti.Product, outcome: Apti.PurchaseOutcome) {
        handlers.onPurchase?(product, outcome)
    }

    func flowController(_ controller: AptiFlowController, didFinishRestore outcome: Apti.RestoreOutcome) {
        handlers.onRestore?(outcome)
    }

    func flowController(_ controller: AptiFlowController, open url: URL) {
        if let onOpenURL = handlers.onOpenURL {
            onOpenURL(url)
        } else {
            UIApplication.shared.open(url)
        }
    }

    func flowController(_ controller: AptiFlowController, didFinish result: AptiUI.FlowResult) {
        handlers.onFinish(result)
    }
}
#endif
