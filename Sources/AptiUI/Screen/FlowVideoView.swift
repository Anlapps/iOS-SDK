#if canImport(UIKit)
@preconcurrency import AVFoundation
import Apti
import UIKit

/// A video under a screen: silent, over its poster until it plays.
final class FlowVideoView: UIView {
    let poster = CALayer()
    let picture = AVPlayerLayer()
    let isLooped: Bool
    var player: AVQueuePlayer?
    var looper: AVPlayerLooper?
    var ready: NSKeyValueObservation?
    var opening: Task<Void, Never>?

    init(asset: String, isLooped: Bool, locate: @escaping @Sendable (String) async -> URL?) {
        self.isLooped = isLooped
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        poster.contentsGravity = .resizeAspectFill
        poster.masksToBounds = true
        picture.videoGravity = .resizeAspectFill
        picture.isHidden = true
        layer.addSublayer(poster)
        layer.addSublayer(picture)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification, object: nil)
        opening = Task { [weak self] in
            guard let url = await locate(asset), let item = await Self.silentItem(url) else { return }
            self?.play(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not made from a file")
    }

    func show(poster picture: FlowMedia.Picture?) {
        poster.contents = picture?.image
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        poster.frame = bounds
        picture.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { player?.pause() } else { resume() }
    }
}

private extension FlowVideoView {
    @objc func resume() {
        guard window != nil else { return }
        player?.play()
    }

    func play(_ item: AVPlayerItem) {
        let player = AVQueuePlayer()
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        if isLooped {
            looper = AVPlayerLooper(player: player, templateItem: item)
        } else {
            // The last frame stays.
            player.actionAtItemEnd = .pause
            player.insert(item, after: nil)
        }
        picture.player = player
        self.player = player
        ready = picture.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in self?.uncover() }
        }
        resume()
    }

    func uncover() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.isHidden = false
        CATransaction.commit()
    }

    /// Only the video's own track: with a sound track even a muted player stops the user's music.
    nonisolated static func silentItem(_ url: URL) async -> AVPlayerItem? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (range, transform) = try? await track.load(.timeRange, .preferredTransform)
        else { return nil }
        let composition = AVMutableComposition()
        guard let silent = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? silent.insertTimeRange(range, of: track, at: .zero)) != nil
        else { return nil }
        silent.preferredTransform = transform
        return await AVPlayerItem(asset: composition)
    }
}

/// What is behind a screen: its fills, bottom to top, a video among them.
final class FlowBackdropView: UIView {
    var layers: [UIView] = []
    var fill: [FlowFill] = []

    func update(_ fill: [FlowFill], drawing: FlowDrawing) {
        isUserInteractionEnabled = false
        if fill != self.fill || layers.isEmpty {
            layers.forEach { $0.removeFromSuperview() }
            layers = fill.map { fill in
                guard case .video(let asset, _, let isLooped) = fill else { return UIView() }
                return FlowVideoView(asset: asset, isLooped: isLooped, locate: drawing.media.locate)
            }
            layers.forEach(addSubview)
            self.fill = fill
        }
        for (view, fill) in zip(layers, fill) {
            view.frame = bounds
            if case .video(_, let poster, _) = fill {
                (view as? FlowVideoView)?.show(poster: drawing.media.picture(poster))
            } else {
                let layer = FlowBox.layer(for: fill, frame: bounds, drawing: drawing, traits: traitCollection)
                view.layer.replaceSublayers(with: layer.map { [$0] } ?? [])
            }
        }
    }
}
#endif
