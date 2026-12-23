import Foundation

/// The queued events on disk, one JSON line each: adding one writes one line, not the whole queue.
struct EventJournal: Sendable {
    let url: URL

    init(directory: URL) {
        url = directory.appendingPathComponent("events.jsonl")
    }

    func load() -> [QueuedEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: Self.newline).compactMap { try? decoder.decode(QueuedEvent.self, from: Data($0)) }
    }

    func append(_ event: QueuedEvent) {
        guard let line = Self.line(event) else { return }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            replace(with: [event])
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    func replace(with events: [QueuedEvent]) {
        let data = events.compactMap(Self.line).reduce(into: Data()) { $0.append($1) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
    }
}

private extension EventJournal {
    static let newline = UInt8(ascii: "\n")

    static func line(_ event: QueuedEvent) -> Data? {
        guard var data = try? JSONEncoder().encode(event) else { return nil }
        data.append(newline)
        return data
    }
}
