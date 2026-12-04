import Foundation
#if canImport(AdServices)
import AdServices
#endif

/// The Apple Search Ads attribution token, or `nil` when there is none.
protocol AdServicesTokenProviding: Sendable {
    func token() async -> String?
}

/// `AAAttribution.attributionToken()`, off the main thread. The simulator has no token.
struct SystemAdServicesToken: AdServicesTokenProviding {
    func token() async -> String? {
        #if canImport(AdServices) && !targetEnvironment(simulator)
        let token = await firstResult(within: 5) {
            await Task.detached(priority: .utility) {
                try? AAAttribution.attributionToken()
            }.value
        }
        guard let token, (1...4_096).contains(token.count) else { return nil }
        return token
        #else
        return nil
        #endif
    }
}
