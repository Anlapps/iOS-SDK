import Foundation
import os

/// The SDK's log. Messages must never carry the API key, the profile id,
/// a JWS or the Apple Search Ads token.
struct Log: Sendable {
    typealias Sink = @Sendable (Apti.LogLevel, String) -> Void

    let level: Apti.LogLevel
    /// Takes the lines instead of the system log: the tests' recorder.
    let sink: Sink?

    init(level: Apti.LogLevel, sink: Sink? = nil) {
        self.level = level
        self.sink = sink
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
        if let sink {
            sink(messageLevel, message)
            return
        }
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
