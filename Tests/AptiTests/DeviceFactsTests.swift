import Foundation
import Testing
@testable import Apti

@Suite struct DeviceFactsTests {
    @Test func simulatorModelPreferred() {
        #expect(MachineIdentifier.current(environment: ["SIMULATOR_MODEL_IDENTIFIER": "iPhone17,1"]) == "iPhone17,1")
        #expect(MachineIdentifier.current(environment: [:]).isEmpty == false)
    }

    @Test func appVersionFallback() {
        #expect(BundleInfo.appVersion(["CFBundleShortVersionString": "1.4.2"]) == "1.4.2")
        #expect(BundleInfo.appVersion(nil) == "unknown")
        #expect(BundleInfo.appVersion(["CFBundleShortVersionString": ""]) == "unknown")
        #expect(BundleInfo.appVersion(["CFBundleShortVersionString": String(repeating: "9", count: 70)]).count == 64)
    }

    struct Row: Sendable, CustomTestStringConvertible {
        let file: String?
        let debug: Bool
        let simulator: Bool
        /// The build carries a provisioning profile: Xcode, ad hoc and enterprise builds do, the App Store's do not.
        var profile = false
        let expected: WireEnvironment
        var testDescription: String { "\(file ?? "nil") debug:\(debug) sim:\(simulator) profile:\(profile)" }
    }

    @Test(arguments: [
        Row(file: "sandboxReceipt", debug: false, simulator: false, expected: .sandbox),
        Row(file: "receipt", debug: false, simulator: false, expected: .production),
        Row(file: nil, debug: true, simulator: false, expected: .sandbox),
        Row(file: "receipt", debug: false, simulator: true, expected: .sandbox),
        Row(file: nil, debug: false, simulator: false, expected: .production),
        // A release build Xcode put on a phone, or an ad hoc one: StoreKit sells them nothing but sandbox.
        Row(file: nil, debug: false, simulator: false, profile: true, expected: .sandbox)
    ])
    func fallbackEnvironment(row: Row) {
        #expect(InstallEnvironmentFallback.environment(
            receiptFileName: row.file, isDebug: row.debug, isSimulator: row.simulator, hasProvisioningProfile: row.profile
        ) == row.expected)
    }

    @Test func systemFactsNonEmpty() async {
        let facts = await SystemDeviceFacts().collect()
        #expect(facts.osVersion.isEmpty == false)
        #expect(facts.deviceModel.isEmpty == false)
        #expect(facts.locale.isEmpty == false)
        #expect(facts.timezone.isEmpty == false)
        #expect(facts.appVersion.isEmpty == false)
    }
}
