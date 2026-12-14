import Foundation
import MediaPlayer
import UIKit

/// Lock screen / Control Center / headphone integration.
final class NowPlayingCenter {
    struct Handlers {
        var play: () -> Void
        var pause: () -> Void
        var togglePlayPause: () -> Void
        var skipForward: () -> Void
        var skipBackward: () -> Void
        var seek: (Double) -> Void
        var changeRate: (Float) -> Void
        var nextChapter: () -> Void
        var previousChapter: () -> Void
    }

    private var handlers: Handlers?
    private var artwork: MPMediaItemArtwork?
    private var artworkItemId: String?

    func configure(handlers: Handlers, skipForward: Double, skipBackward: Double) {
        self.handlers = handlers
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.skipForwardCommand.removeTarget(nil)
        center.skipBackwardCommand.removeTarget(nil)
        center.changePlaybackPositionCommand.removeTarget(nil)
        center.changePlaybackRateCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)

        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.handlers?.play() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.handlers?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.handlers?.togglePlayPause() }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.handlers?.skipForward() }
            return .success
        }
        center.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.handlers?.skipBackward() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            MainActor.assumeIsolated { self?.handlers?.seek(position) }
            return .success
        }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            let rate = event.playbackRate
            MainActor.assumeIsolated { self?.handlers?.changeRate(rate) }
            return .success
        }
        // Headphone double/triple-press map to next/previous track: use them for chapters.
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.handlers?.nextChapter() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.handlers?.previousChapter() }
            return .success
        }

        updateSkipIntervals(forward: skipForward, backward: skipBackward)
        center.changePlaybackRateCommand.supportedPlaybackRates = AppSettings.playbackRates.map { NSNumber(value: $0) }
        // Show skip buttons (not next/previous) on the lock screen.
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
    }

    func updateSkipIntervals(forward: Double, backward: Double) {
        let center = MPRemoteCommandCenter.shared()
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: forward)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: backward)]
    }

    struct Snapshot {
        var itemId: String
        var title: String
        var album: String
        var artist: String
        var elapsed: Double
        var duration: Double
        var rate: Float
        var isPlaying: Bool
        var chapterNumber: Int?
        var chapterCount: Int?
    }

    func update(_ snapshot: Snapshot) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: snapshot.title,
            MPMediaItemPropertyAlbumTitle: snapshot.album,
            MPMediaItemPropertyArtist: snapshot.artist,
            MPMediaItemPropertyPlaybackDuration: snapshot.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: snapshot.isPlaying ? Double(snapshot.rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(snapshot.rate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let chapterNumber = snapshot.chapterNumber, let chapterCount = snapshot.chapterCount {
            info[MPNowPlayingInfoPropertyChapterNumber] = chapterNumber
            info[MPNowPlayingInfoPropertyChapterCount] = chapterCount
        }
        if let artwork, artworkItemId == snapshot.itemId {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = snapshot.isPlaying ? .playing : .paused
    }

    func setArtwork(_ image: UIImage?, itemId: String) {
        artworkItemId = itemId
        guard let image else {
            artwork = nil
            return
        }
        artwork = Self.makeArtwork(image)
    }

    /// Built outside the main actor: MediaPlayer calls the request handler on a background queue.
    private nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        artwork = nil
        artworkItemId = nil
    }
}
