import MediaPlayer
import UIKit

/// What plays, for iOS: the lock screen, Control Center, a headset's buttons and a car's screen, with the episode, its
/// cover and place, and their play, pause, skips and drag of the place given to the player.
@MainActor
final class PodcastLockScreen {
    struct State: Equatable {
        var id = "", title = "", podcast = "", image = ""
        var at = 0.0, length = 0.0
        var playing = false
    }

    private var last = State()
    private var cover: (id: String, art: MPMediaItemArtwork)?
    private var ready = false

    /// Once, as the first episode starts: an app that has said it takes these is where a headset's button goes
    private func prepare() {
        guard !ready else { return }
        ready = true
        let c = MPRemoteCommandCenter.shared()
        Self.hear(c.playCommand) { $0.resume() }
        Self.hear(c.pauseCommand) { $0.pause() }
        Self.hear(c.togglePlayPauseCommand) { $0.toggle() }
        Self.hear(c.stopCommand) { $0.pause() }
        Self.hear(c.skipBackwardCommand) { $0.skip(by: -Double(PodcastSettings.back)) }
        Self.hear(c.skipForwardCommand) { $0.skip(by: Double(PodcastSettings.on)) }
        Self.seek(c.changePlaybackPositionCommand)
        for other in [c.nextTrackCommand, c.previousTrackCommand] { other.isEnabled = false }    // they would hide the skips
        lengths()
    }

    /// After a setting changed too
    func lengths() {
        let c = MPRemoteCommandCenter.shared()
        c.skipBackwardCommand.preferredIntervals = [NSNumber(value: PodcastSettings.back)]
        c.skipForwardCommand.preferredIntervals = [NSNumber(value: PodcastSettings.on)]
    }

    // iOS calls these where it likes: made outside the main actor, as Swift 6 traps a closure of its called elsewhere

    nonisolated private static func hear(_ command: MPRemoteCommand, _ act: @escaping @MainActor @Sendable (PodcastPlayer) -> Void) {
        command.addTarget { _ in
            Task { @MainActor in act(PodcastPlayer.shared) }
            return .success
        }
    }

    nonisolated private static func seek(_ command: MPChangePlaybackPositionCommand) {
        command.addTarget { event in
            guard let to = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in PodcastPlayer.shared.seek(to: to) }
            return .success
        }
    }

    nonisolated private static func artwork(_ data: Data) -> MPMediaItemArtwork? {
        guard let image = UIImage(data: data) else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// Told at each change, not each second: iOS counts on from the place itself
    func show(_ s: State) {
        prepare()
        last = s
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: s.title, MPMediaItemPropertyArtist: s.podcast, MPMediaItemPropertyAlbumTitle: s.podcast,
            MPMediaItemPropertyMediaType: MPMediaType.podcast.rawValue,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: s.at,
            MPNowPlayingInfoPropertyPlaybackRate: s.playing ? 1.0 : 0.0, MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if s.length > 0 { info[MPMediaItemPropertyPlaybackDuration] = s.length }
        if let cover, cover.id == s.id { info[MPMediaItemPropertyArtwork] = cover.art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = s.playing ? .playing : .paused     // a device sees it for itself, the simulator doesn't
        if cover?.id != s.id, !s.image.isEmpty { fetchCover(s) }
    }

    private func fetchCover(_ s: State) {
        Task {
            let local = PodcastsAPI.copy.isLocal(PodcastsCopy.podcast(of: s.id))
            guard let data = await PodcastCovers.shared.cover(s.image, local: local), let art = Self.artwork(data), last.id == s.id else { return }
            cover = (s.id, art)
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = art
        }
    }

    func clear() {
        last = State()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}
