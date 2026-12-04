import Foundation
import StoreKit
#if canImport(UIKit)
import UIKit
#endif

/// The device fields of the profile, collected on each registration.
struct DeviceFacts: Sendable, Equatable {
    let appVersion: String
    let build: String?
    let osVersion: String
    let deviceModel: String
    let locale: String
    let timezone: String
    let idfv: String?
    /// The storefront's alpha-3 code; the server stores it as alpha-2.
    let storeCountry: String?
}

protocol DeviceFactsProviding: Sendable {
    func collect() async -> DeviceFacts
}

struct SystemDeviceFacts: DeviceFactsProviding {
    func collect() async -> DeviceFacts {
        let info = Bundle.main.infoDictionary
        let system = await Self.systemValues()
        let storeCountry = await firstResult(within: Self.storefrontTimeout) { await Storefront.current?.countryCode }
        return DeviceFacts(
            appVersion: BundleInfo.appVersion(info),
            build: BundleInfo.build(info),
            osVersion: Self.limited(system.osVersion),
            deviceModel: MachineIdentifier.current(),
            locale: Self.limited(Locale.current.identifier),
            timezone: Self.limited(TimeZone.current.identifier),
            idfv: system.idfv,
            storeCountry: storeCountry
        )
    }
}

/// The hardware model (`iPhone16,1`), not the marketing name. The simulator
/// reports the model it simulates.
enum MachineIdentifier {
    static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let simulated = environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return simulated
        }
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine.isEmpty ? "unknown" : String(machine.prefix(128))
    }
}

/// Values read from the app's Info.plist; the server takes at most 64 characters.
enum BundleInfo {
    static func appVersion(_ info: [String: Any]?) -> String {
        let version = (info?["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return version.isEmpty ? "unknown" : String(version.prefix(64))
    }

    static func build(_ info: [String: Any]?) -> String? {
        guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return nil }
        return String(build.prefix(64))
    }
}

private extension SystemDeviceFacts {
    static let storefrontTimeout: TimeInterval = 5

    struct SystemValues: Sendable {
        let osVersion: String
        let idfv: String?
    }

    static func limited(_ value: String) -> String {
        String(value.prefix(64))
    }

    static func systemValues() async -> SystemValues {
        #if canImport(UIKit)
        return await MainActor.run {
            SystemValues(
                osVersion: UIDevice.current.systemVersion,
                idfv: UIDevice.current.identifierForVendor?.uuidString
            )
        }
        #else
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let text = version.patchVersion == 0
            ? "\(version.majorVersion).\(version.minorVersion)"
            : "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return SystemValues(osVersion: text, idfv: nil)
        #endif
    }
}
