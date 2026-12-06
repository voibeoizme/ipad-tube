import MediaPlayer
import UIKit

/// Điều khiển ở Màn hình khóa, Control Center và tai nghe Bluetooth.
final class NowPlaying {
    static let shared = NowPlaying()

    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onToggle: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrev: (() -> Void)?
    var onSeek: ((Double) -> Void)?
    var onSkip: ((Double) -> Void)?

    private var currentId: String?
    private var artwork: MPMediaItemArtwork?
    private var lastPush = Date.distantPast
    private var lastRate: Double = -1

    private init() {
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.isEnabled = true
        cc.playCommand.addTarget { [weak self] _ in
            self?.onPlay?()
            return .success
        }
        cc.pauseCommand.isEnabled = true
        cc.pauseCommand.addTarget { [weak self] _ in
            self?.onPause?()
            return .success
        }
        cc.togglePlayPauseCommand.isEnabled = true
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.onToggle?()
            return .success
        }
        cc.nextTrackCommand.addTarget { [weak self] _ in
            self?.onNext?()
            return .success
        }
        cc.previousTrackCommand.addTarget { [weak self] _ in
            self?.onPrev?()
            return .success
        }
        cc.skipForwardCommand.isEnabled = true
        cc.skipForwardCommand.preferredIntervals = [10]
        cc.skipForwardCommand.addTarget { [weak self] _ in
            self?.onSkip?(10)
            return .success
        }
        cc.skipBackwardCommand.isEnabled = true
        cc.skipBackwardCommand.preferredIntervals = [10]
        cc.skipBackwardCommand.addTarget { [weak self] _ in
            self?.onSkip?(-10)
            return .success
        }
        cc.changePlaybackPositionCommand.isEnabled = true
        cc.changePlaybackPositionCommand.addTarget { [weak self] ev in
            guard let e = ev as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.onSeek?(e.positionTime)
            return .success
        }
    }

    func update(video: Video, elapsed: Double, duration: Double, rate: Double, hasNext: Bool, hasPrev: Bool, force: Bool = false) {
        if currentId != video.id {
            currentId = video.id
            artwork = nil
            let vid = video.id
            ImageLoader.shared.load(Core.shared.thumbURL(vid, hq: true)) { [weak self] img in
                guard let self = self, self.currentId == vid, let img = img else { return }
                self.artwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
                self.push(video: video, elapsed: elapsed, duration: duration, rate: rate, hasNext: hasNext, hasPrev: hasPrev)
            }
        }
        let now = Date()
        if !force && rate == lastRate && now.timeIntervalSince(lastPush) < 2.0 {
            return
        }
        push(video: video, elapsed: elapsed, duration: duration, rate: rate, hasNext: hasNext, hasPrev: hasPrev)
    }

    private func push(video: Video, elapsed: Double, duration: Double, rate: Double, hasNext: Bool, hasPrev: Bool) {
        lastPush = Date()
        lastRate = rate
        let cc = MPRemoteCommandCenter.shared()
        cc.nextTrackCommand.isEnabled = hasNext
        cc.previousTrackCommand.isEnabled = hasPrev || elapsed > 3

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: video.title,
            MPMediaItemPropertyArtist: video.channel ?? "YouTube",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed.isFinite ? max(0, elapsed) : 0,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
        ]
        if duration.isFinite && duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let art = artwork {
            info[MPMediaItemPropertyArtwork] = art
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clear() {
        currentId = nil
        artwork = nil
        lastRate = -1
        onPlay = nil
        onPause = nil
        onToggle = nil
        onNext = nil
        onPrev = nil
        onSeek = nil
        onSkip = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
