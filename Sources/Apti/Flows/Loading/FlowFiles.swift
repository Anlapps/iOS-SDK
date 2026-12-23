import CryptoKit
import Foundation

/// The flows' files on the device: published files by their hash, the manifests, and what the
/// server decided. Kept in Application Support, out of backups: all of it can be downloaded again.
struct FlowFiles: Sendable {
    enum Kind: String, Sendable {
        case bundle = "b"
        case asset = "a"
    }

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    static func defaultDirectory() -> URL {
        FileStateStore.defaultDirectory().appendingPathComponent("flows", isDirectory: true)
    }

    /// Where the file is, when the device has it.
    func existing(_ kind: Kind, hash: String, pathExtension: String = "") -> URL? {
        let url = url(kind, hash: hash, pathExtension: pathExtension)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Keeps a downloaded file, unless its bytes are not the ones its name promises.
    func keep(_ data: Data, _ kind: Kind, hash: String, pathExtension: String = "") -> URL? {
        guard Self.sha256(data) == hash else { return nil }
        let url = url(kind, hash: hash, pathExtension: pathExtension)
        return write(data, to: url) ? url : nil
    }

    func read<Value: Decodable>(_ name: String, as type: Value.Type = Value.self) -> Value? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func write(_ value: some Encodable, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        _ = write(data, to: directory.appendingPathComponent(name))
    }

    func write(_ data: Data, named name: String) {
        _ = write(data, to: directory.appendingPathComponent(name))
    }

    /// Drops the published files nobody opened for a long time. An opened file is touched.
    func evict(olderThan age: TimeInterval, now: Date) {
        for kind in [Kind.bundle, .asset] {
            let folder = directory.appendingPathComponent(kind.rawValue, isDirectory: true)
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey]
            )) ?? []
            for file in files {
                let touched = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let touched, now.timeIntervalSince(touched) > age {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    func touch(_ url: URL, now: Date) {
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension FlowFiles {
    func url(_ kind: Kind, hash: String, pathExtension: String) -> URL {
        let name = pathExtension.isEmpty ? hash : "\(hash).\(pathExtension)"
        return directory.appendingPathComponent(kind.rawValue, isDirectory: true).appendingPathComponent(name)
    }

    func write(_ data: Data, to url: URL) -> Bool {
        let manager = FileManager.default
        if !manager.fileExists(atPath: directory.path) {
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
            var root = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
        }
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        return (try? data.write(to: url, options: options)) != nil
    }
}
