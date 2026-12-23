#if canImport(UIKit)
import Apti
import ImageIO
import UIKit

/// The pictures of a flow: loaded once each, off the main thread, and kept while the flow is shown.
@MainActor
final class FlowMedia {
    struct Picture: Sendable {
        let image: CGImage
        /// Of the file: a picture without a size of its own is as large, a pixel for a point.
        let size: CGSize
    }

    let locate: @Sendable (String) async -> URL?
    /// A picture has come: what shows it must be laid out and drawn again.
    var onPicture: (String) -> Void = { _ in }
    var pictures: [String: Picture] = [:]
    var loading: [String: Task<Void, Never>] = [:]

    init(locate: @escaping @Sendable (String) async -> URL?) {
        self.locate = locate
    }

    /// The picture, when it is here; otherwise it starts loading.
    func picture(_ hash: String) -> Picture? {
        if let picture = pictures[hash] { return picture }
        load(hash)
        return nil
    }

    func load(_ hash: String) {
        guard pictures[hash] == nil, loading[hash] == nil else { return }
        let locate = locate
        loading[hash] = Task { [weak self] in
            guard let url = await locate(hash), let picture = await Self.read(url), let self else { return }
            self.pictures[hash] = picture
            self.onPicture(hash)
        }
    }

    /// Waits for the pictures, those that come.
    func wait(for hashes: Set<String>) async {
        hashes.forEach(load)
        for hash in hashes { await loading[hash]?.value }
    }
}

private extension FlowMedia {
    /// No picture is drawn larger than the longest side of a screen in pixels, give or take.
    nonisolated static let maxSide = 4_096

    /// Decodes here, so the main thread only shows it.
    nonisolated static func read(_ url: URL) async -> Picture? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(Int(max(width, height)), maxSide)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Orientations 5 to 8 lie on their side.
        let isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return Picture(image: image, size: isTurned ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
    }
}
#endif
