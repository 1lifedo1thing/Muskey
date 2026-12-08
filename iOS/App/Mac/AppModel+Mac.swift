import Foundation

/// How the player plays songs of a Mac. A song with a copy on the iPhone, or one small enough to arrive within three
/// seconds, plays from the file. Every other one plays on the Mac: with the output on the iPhone, the Mac's sound
/// streams to it while the copy arrives behind the stream, and the iPhone takes over from the copy; with the output on
/// the Mac, the iPhone only sends the changes.
extension AppModel {
    var macLink: MacLink? { mac as? MacLink }

    /// Where the song that plays on the Mac is, from the Mac's last answer.
    var macPlayback: MacPlayback? { macLink?.playback }

    /// The song's file on the iPhone: a song of the Muskey folder, or the copy of a song of a Mac's folders once it
    /// arrived. Nil while such a song plays on the Mac or streams ahead of its copy, and for a song of another app.
    func fileOnPhone(of song: Song) -> URL? {
        switch song.source {
        case let .local(path): Library.folder.appendingPathComponent(path)
        case .mac: mac?.cachedFile(for: song)
        case .macStream: nil
        }
    }

    func openMac(_ song: Song, on player: Player) async throws {
        guard let mac else { throw CocoaError(.featureUnsupported) }
        let output = mac.output
        if case .mac = song.source, output == .iPhone {
            if let file = macLink?.cache.file(for: song, touch: true) ?? mac.cachedFile(for: song) {
                try await playCopy(file, of: song, on: player)
                return
            }
            let limit = Int64(settings.sizeLimitMB) * 1_000_000
            let seconds = mac.estimatedSeconds(forBytes: song.size)
            if MacCopyRule.copiesFirst(size: song.size, limit: limit, seconds: seconds, output: output, source: song.source) {
                player.setActivity(.init(title: "Copying", progress: 0))
                let file = try await mac.copy(song) { value in
                    Task { @MainActor in
                        guard player.song?.id == song.id, player.activity != nil else { return }
                        player.setActivity(.init(title: "Copying", progress: value))
                    }
                }
                player.setActivity(nil)
                try await playCopy(file, of: song, on: player)
                return
            }
        }
        let stream = try await mac.stream(song)
        player.setStreaming(true)
        player.streamOutput = output
        // The Mac changes the key and tempo; the iPhone plays its sound as it arrives.
        player.engine.setSemitones(0)
        player.engine.setSpeed(1)
        if output == .iPhone {
            try await player.engine.loadStream(stream.url, headers: stream.headers)
        } else {
            player.engine.pause()
        }
        player.setDuration(song.duration > 0 ? song.duration : macPlayback?.duration ?? 0)
        fetchLyrics(song, audio: nil)
        if case .mac = song.source, output == .iPhone { copyBehindStream(song, on: player) }
    }

    private func playCopy(_ file: URL, of song: Song, on player: Player) async throws {
        await endMacStream()
        player.setDuration(try await player.engine.load(file))
        player.setStreaming(false)
        if let stems = macLink?.cache.stems(for: song) { player.engine.useStems(at: stems) }
        fetchLyrics(song, audio: file)
    }

    /// Before the iPhone plays a file: the Mac pauses the song that it played for the iPhone, and its speakers play
    /// again.
    func endMacStream() async {
        player.streamOutput = nil
        await macLink?.endStream(pause: true)
    }

    private func copyBehindStream(_ song: Song, on player: Player) {
        Task { @MainActor [weak self] in
            guard let mac = self?.mac, let file = try? await mac.copy(song, progress: { _ in }) else { return }
            await self?.switchToCopy(file, of: song, on: player)
        }
    }

    /// The copy arrived while the song streams: the iPhone plays it from the moment that it hears, with the same
    /// changes, and the Mac pauses.
    func switchToCopy(_ file: URL, of song: Song, on player: Player) async {
        guard player.song?.id == song.id, player.streaming, player.streamOutput == .iPhone else { return }
        let playing = player.isPlaying
        do {
            try await player.engine.switchToFile(file, at: player.time)
        } catch {
            return
        }
        guard player.song?.id == song.id, player.streaming else { return }
        player.setStreaming(false)
        player.streamOutput = nil
        player.engine.setSemitones(Double(player.semitones))
        player.engine.setSpeed(player.speed)
        if player.volumes.values.contains(where: { abs($0 - 1) > 0.001 }) {
            if let stems = macLink?.cache.stems(for: song) { player.engine.useStems(at: stems) } else { player.separateStems() }
            player.engine.setStemVolumes(player.volumes)
        }
        if let loop = player.loop { player.engine.setLoop(loop) }
        if playing { player.engine.play() } else { player.engine.pause() }
        player.refresh()
        // Lyrics that wait for a timing can be timed with the copy now, unless a Mac times them already.
        if case .ready(_, _, true) = lyrics, !macLyricsTiming.contains(song.id) {
            Task { @MainActor in await timeLyrics(song, audio: file) }
        }
        // Lyrics that no source has and that no Mac could write can be written with the copy now.
        if lyrics == .unavailable { startWritingLyrics(song, audio: file) }
        await macLink?.endStream(pause: true)
    }

    /// The song started on the Mac: the iPhone's changes for it go there, or the Mac's own key and tempo come over when
    /// the iPhone remembers nothing for the song.
    func startedOnMac(_ song: Song, remembered: SongMemory?, on player: Player) async {
        if remembered == nil, let playback = macPlayback, playback.shift != 0 || abs(playback.speed - 1) > 0.001 {
            player.adoptRemote(semitones: playback.shift, speed: playback.speed)
        }
        await sendChanges(of: player)
        if player.streamOutput == .iPhone { player.engine.play() }
        if macPlayback?.playing == false { await mac?.send(.play) }
    }

    /// The key, tempo and instruments of the player, for the Mac, where they differ from what the Mac plays.
    func sendChanges(of player: Player) async {
        guard let mac else { return }
        if player.semitones != macPlayback?.shift ?? 0 { await mac.send(.semitones(player.semitones)) }
        if abs(player.speed - (macPlayback?.speed ?? 1)) > 0.001 { await mac.send(.speed(player.speed)) }
        await mac.send(.volumes(player.volumes))
        if let loop = player.loop { await mac.send(.loop(loop)) }
    }

    func sendToMac(_ command: RemoteCommand) {
        Task { @MainActor in
            await mac?.send(command)
            player.refresh()
        }
    }

    /// True once, when the song that streams ended on the Mac.
    func macSongEnded() -> Bool { macLink?.streamEnded() ?? false }

    /// The Output setting changed while a song of the Mac plays.
    func macOutputChanged() {
        guard let mac, let song = player.song, song.macID != nil else { return }
        let output = mac.output
        if player.streaming {
            guard player.streamOutput != output else { return }
            player.streamOutput = output
            Task { @MainActor in
                if output == .mac {
                    player.engine.pause()
                    await macLink?.leave()
                } else if let stream = try? await macLink?.listen() {
                    try? await player.engine.loadStream(stream.url, headers: stream.headers)
                    player.engine.play()
                    if case .mac = song.source { copyBehindStream(song, on: player) }
                }
                player.refresh()
            }
        } else if output == .mac, case .mac = song.source {
            // The iPhone plays its copy: the Mac takes the song over from the same moment.
            let at = player.time
            let playing = player.isPlaying
            Task { @MainActor in
                guard (try? await mac.stream(song)) != nil, player.song?.id == song.id else { return }
                player.engine.pause()
                player.setStreaming(true)
                player.streamOutput = .mac
                await sendChanges(of: player)
                await mac.send(.seek(at))
                if !playing { await mac.send(.pause) }
                player.refresh()
            }
        }
    }
}
