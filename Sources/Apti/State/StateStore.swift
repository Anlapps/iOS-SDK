import Foundation

protocol StateStoring: Sendable {
    func load() -> PersistedState
    func save(_ state: PersistedState)
}

/// `state.json` in Application Support, readable after the first unlock.
/// A missing, unreadable or newer-format file reads as empty.
struct FileStateStore: StateStoring {
    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    /// `Application Support/<bundle id>/apti`.
    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "apti", isDirectory: true)
            .appendingPathComponent("apti", isDirectory: true)
    }

    func load() -> PersistedState {
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? Self.decoder.decode(PersistedState.self, from: data),
              state.formatVersion <= PersistedState.currentFormatVersion
        else { return .empty }
        return state
    }

    func save(_ state: PersistedState) {
        guard let data = try? Self.encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: fileURL, options: .atomic)
        #endif
    }
}

private extension FileStateStore {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    var fileURL: URL {
        directory.appendingPathComponent("state.json")
    }
}
