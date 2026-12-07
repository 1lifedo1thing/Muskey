import MediaPlayer
import UIKit

/// Keeps MPNowPlayingInfoCenter in step with the player and answers the system's remote commands (Lock Screen,
/// Control Center, headphones, the car's buttons and CarPlay's Now Playing).
@MainActor
final class NowPlayingCenter {
    static let shared = NowPlayingCenter()

    private weak var model: AppModel?
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var last: Snapshot?
    private var artwork: (albumID: String, artwork: MPMediaItemArtwork)?
    private var artworkTask: Task<Void, Never>?
    let infoCenter: MPNowPlayingInfoCenter

    init(infoCenter: MPNowPlayingInfoCenter = .default()) {
        self.infoCenter = infoCenter
    }

    /// Everything that changes the info dictionary except the clock, which the system extrapolates from the rate.
    private struct Snapshot: Equatable {
        var songID: String
        var albumLine: String
        var duration: TimeInterval
        var playing: Bool
        var speed: Double
        var hasArtwork: Bool
    }

    func attach(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        registerCommands()
        update(model)
    }

    func update(_ model: AppModel) {
        let player = model.player
        guard let song = player.song, var info = NowPlayingText.info(player) else {
            if last != nil { infoCenter.nowPlayingInfo = nil; infoCenter.playbackState = .stopped }
            last = nil
            return
        }
        if artwork?.albumID != song.albumID { loadArtwork(for: song, model: model) }
        let snapshot = Snapshot(songID: song.id, albumLine: NowPlayingText.albumLine(player), duration: player.duration,
                                playing: player.isPlaying, speed: player.speed, hasArtwork: artwork?.albumID == song.albumID)
        // The system moves the elapsed time by the rate, so a new dictionary is only needed when something else
        // changed or the clock jumped (a seek, a loop, From the start).
        if snapshot == last, !clockJumped(player) { return }
        last = snapshot
        if let artwork, artwork.albumID == song.albumID { info[MPMediaItemPropertyArtwork] = artwork.artwork }
        infoCenter.nowPlayingInfo = info
        lastWrite = Date()
        infoCenter.playbackState = player.isPlaying ? .playing : .paused
        updateCommandAvailability(player)
    }

    private func clockJumped(_ player: Player) -> Bool {
        guard let info = infoCenter.nowPlayingInfo,
              let elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double,
              let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double else { return true }
        let expected = elapsed + rate * Date().timeIntervalSince(lastWrite)
        return abs(expected - player.time) > 1
    }

    private var lastWrite = Date()

    private func loadArtwork(for song: Song, model: AppModel) {
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            guard let image = await model.artwork.image(for: song), !Task.isCancelled, let self else { return }
            self.artwork = (song.albumID, MPMediaItemArtwork(boundsSize: image.size) { _ in image })
            self.last = nil
            self.update(model)
        }
    }

    // MARK: Remote commands

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        add(center.playCommand) { player in
            if !player.isPlaying { player.togglePlay() }
            return .success
        }
        add(center.pauseCommand) { player in
            if player.isPlaying { player.togglePlay() }
            return .success
        }
        add(center.togglePlayPauseCommand) { player in
            player.togglePlay()
            return .success
        }
        add(center.nextTrackCommand) { player in
            Task { await player.next() }
            return .success
        }
        add(center.previousTrackCommand) { player in
            Task { await player.previous() }
            return .success
        }
        let position = center.changePlaybackPositionCommand
        position.isEnabled = true
        commandTargets.append((position, position.addTarget { [weak self] event in
            MainActor.assumeIsolated {
                guard let player = self?.model?.player, player.song != nil,
                      let event = event as? MPChangePlaybackPositionCommandEvent else { return .noActionableNowPlayingItem }
                player.seek(to: event.positionTime)
                return .success
            }
        }))
        // Muskey has no ratings, skips by interval or shuffle, so those stay off and CarPlay doesn't show them.
        for command in [center.skipForwardCommand, center.skipBackwardCommand, center.seekForwardCommand, center.seekBackwardCommand,
                        center.changeShuffleModeCommand, center.changeRepeatModeCommand, center.likeCommand, center.dislikeCommand,
                        center.bookmarkCommand, center.ratingCommand, center.changePlaybackRateCommand] {
            command.isEnabled = false
        }
    }

    private func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> MPRemoteCommandHandlerStatus) {
        command.isEnabled = true
        let target = command.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let player = self?.model?.player, player.song != nil else { return .noActionableNowPlayingItem }
                return action(player)
            }
        }
        commandTargets.append((command, target))
    }

    private func updateCommandAvailability(_ player: Player) {
        let center = MPRemoteCommandCenter.shared()
        let list = player.contextSongs
        let index = player.song.flatMap { song in list.firstIndex { $0.id == song.id } }
        center.nextTrackCommand.isEnabled = index.map { $0 + 1 < list.count } ?? false || !player.library.queueIDs.isEmpty
        center.previousTrackCommand.isEnabled = player.song != nil
    }

    /// Removes the handlers (tests attach their own model).
    func detach() {
        for (command, target) in commandTargets { command.removeTarget(target) }
        commandTargets = []
        model = nil
        last = nil
        artwork = nil
        infoCenter.nowPlayingInfo = nil
    }
}
