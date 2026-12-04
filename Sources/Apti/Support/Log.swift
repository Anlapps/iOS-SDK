import Foundation
import os

/// The SDK's log. Messages must never carry the API key, the profile id,
/// a JWS or the Apple Search Ads token.
struct Log: Sendable {
    let level: Apti.LogLevel

    init(level: Apti.LogLevel) {
        self.level = level
    }

    func debug(_ message: @autoclosure () -> String) {
        write(.debug, message())
    }

    func info(_ message: @autoclosure () -> String) {
        write(.info, message())
    }

    func warning(_ message: @autoclosure () -> String) {
        write(.warning, message())
    }

    func error(_ message: @autoclosure () -> String) {
        write(.error, message())
    }
}

private extension Log {
    static let logger = Logger(subsystem: "apti.sdk", category: "Apti")

    func write(_ messageLevel: Apti.LogLevel, _ message: String) {
        guard level != .none, messageLevel >= level else { return }
        switch messageLevel {
        case .debug:
            Self.logger.debug("\(message, privacy: .public)")
        case .info:
            Self.logger.info("\(message, privacy: .public)")
        case .warning:
            Self.logger.warning("\(message, privacy: .public)")
        case .error, .none:
            Self.logger.error("\(message, privacy: .public)")
        }
    }
}
