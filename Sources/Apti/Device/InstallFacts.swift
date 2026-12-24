import Foundation
import StoreKit

/// What StoreKit says about the install: its environment and when this Apple ID
/// first got the app.
struct InstallFacts: Sendable, Equatable {
    let environment: WireEnvironment
    /// `AppTransaction.originalPurchaseDate`; `nil` when StoreKit did not answer.
    let originalPurchaseDate: Date?
}

protocol InstallFactsProviding: Sendable {
    func collect() async -> InstallFacts
}

/// `AppTransaction.shared`, given up after `timeout` seconds; then the build
/// type and the receipt file name.
struct SystemInstallFacts: InstallFactsProviding {
    let timeout: TimeInterval

    init(timeout: TimeInterval = 5) {
        self.timeout = timeout
    }

    func collect() async -> InstallFacts {
        if let facts = await firstResult(within: timeout, Self.appTransactionFacts) {
            return facts
        }
        return InstallFacts(environment: InstallEnvironmentFallback.current(), originalPurchaseDate: nil)
    }
}

/// The environment without `AppTransaction`: debug and simulator builds are
/// sandbox, so is a TestFlight build (its receipt is `sandboxReceipt`), and so is a
/// build that carries a provisioning profile (`embedded.mobileprovision`: Xcode, ad hoc and
/// enterprise builds; the App Store removes it). StoreKit sells such builds sandbox only.
enum InstallEnvironmentFallback {
    static func environment(
        receiptFileName: String?, isDebug: Bool, isSimulator: Bool, hasProvisioningProfile: Bool
    ) -> WireEnvironment {
        if isDebug || isSimulator || receiptFileName == "sandboxReceipt" || hasProvisioningProfile {
            return .sandbox
        }
        return .production
    }

    static func current() -> WireEnvironment {
        environment(
            receiptFileName: Bundle.main.appStoreReceiptURL?.lastPathComponent,
            isDebug: isDebugBuild,
            isSimulator: isSimulatorBuild,
            hasProvisioningProfile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil
        )
    }
}

private extension SystemInstallFacts {
    @Sendable static func appTransactionFacts() async -> InstallFacts? {
        guard let result = try? await AppTransaction.shared,
              case .verified(let transaction) = result
        else { return nil }
        let environment: WireEnvironment = transaction.environment == .production ? .production : .sandbox
        return InstallFacts(environment: environment, originalPurchaseDate: transaction.originalPurchaseDate)
    }
}

private extension InstallEnvironmentFallback {
    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static var isSimulatorBuild: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
}
