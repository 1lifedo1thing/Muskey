import Foundation

/// How the player plays songs of a Mac. A song with a copy on the iPhone, or one small enough to arrive within three
/// seconds, plays from the file. Every other one plays on the Mac: with the output on the iPhone, the Mac's sound
/// streams to it while the copy arrives behind the stream, and the iPhone takes over from the copy; with the output on
/// the Mac, the iPhone only sends the changes. With Mac songs set to Stream, only a copy that is on the iPhone already
/// plays from a file, and nothing new is copied. While the Mac doesn't answer, a song with a copy plays from it whatever
/// the output, and a song without one fails at once instead of waiting for the Mac.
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
        let answers = macAnswers(song.macID)
        if case .mac = song.source, output == .iPhone || !answers,
           let file = macLink?.cache.file(for: song, touch: true) ?? mac.cachedFile(for: song) {
            try await playCopy(file, of: song, on: player)
            return
        }
        guard answers else { throw MacLink.Failure.unreachable(mac.mac(id: song.macID)?.name ?? "") }
        if case .mac = song.source, output == .iPhone {
            let limit = Int64(settings.sizeLimitMB) * 1_000_000
            let seconds = mac.estimatedSeconds(forBytes: song.size)
            if MacCopyRule.copiesFirst(size: song.size, limit: limit, seconds: seconds, output: output, source: song.source,
                                       mode: settings.macSongs) {
                player.setActivity(.init(title: "Copying", progress: 0))
                let arrived = MacArrival()
                let file = try await watched(song, arrived) {
                    try await mac.copy(song) { value in
                        Task { @MainActor in
                            if value > 0 { arrived.any = true }
                            guard player.song?.id == song.id, player.activity != nil else { return }
                            player.setActivity(.init(title: "Copying", progress: value))
                        }
                    }
                }
                player.setActivity(nil)
                try await playCopy(file, of: song, on: player)
                return
            }
        }
        let stream = try await watched(song) { try await mac.stream(song) }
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
        if MacCopyRule.copiesBehind(output: output, source: song.source, mode: settings.macSongs) { copyBehindStream(song, on: player) }
    }

    /// Runs a request of a play to the song's Mac. When nothing arrived from the Mac after 3 seconds, the Mac is asked
    /// whether it still answers, and a Mac that went away since its last answer fails the play within the probe's
    /// timeout, instead of the request's own timeout of 20 or 30 seconds. The request isn't waited for after that: a
    /// copy that the Mac never answers ends with its timeout, behind the next song.
    private func watched<T: Sendable>(_ song: Song, _ arrived: MacArrival = MacArrival(),
                                      _ run: @escaping @MainActor () async throws -> T) async throws -> T {
        guard let mac, let info = mac.mac(id: song.macID) else { return try await run() }
        let once = MacOnce<T>()
        return try await withCheckedThrowingContinuation { continuation in
            once.continuation = continuation
            Task { @MainActor in
                do { once.finish(.success(try await run())) } catch { once.finish(.failure(error)) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                guard !once.finished, !arrived.any else { return }
                let status = await mac.check(info)
                macsChanged()
                if status != .connected { once.finish(.failure(MacLink.Failure.unreachable(info.name))) }
            }
        }
    }

    private func playCopy(_ file: URL, of song: Song, on player: Player) async throws {
        endMacStream()
        player.setDuration(try await player.engine.load(file))
        player.setStreaming(false)
        if let stems = macLink?.cache.stems(for: song) { player.engine.useStems(at: stems) }
        fetchLyrics(song, audio: file)
    }

    /// Before the iPhone plays a file: the Mac pauses the song that it played for the iPhone, and its speakers play
    /// again. The file doesn't wait for the Mac's answer.
    func endMacStream() {
        player.streamOutput = nil
        macLink?.endStream(pause: true)
    }

    /// The Mac stopped answering while its song streams. The copy takes over from the moment that was heard when it
    /// arrived already; otherwise the song stops, and the activity pill says Not reachable, with Retry.
    func macStreamLost() {
        guard player.streaming, let song = player.song else { return }
        if case .mac = song.source, player.streamOutput == .iPhone, let file = mac?.cachedFile(for: song) {
            Task { await switchToCopy(file, of: song, on: player) }
            return
        }
        player.engine.pause()
        player.setStreaming(false)
        player.streamOutput = nil
        macLink?.endStream(pause: false)
        player.setActivity(.init(title: "Not reachable", progress: nil, failed: true))
        player.refresh()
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
        macLink?.endStream(pause: true)
    }

    /// The song started on the Mac: the iPhone's changes for it go there, or the Mac's own key and tempo come over when
    /// the iPhone remembers nothing for the song. The iPhone's kept key, tempo and instruments win over the Mac's, and
    /// the Mac's own Keep toggles leave the song alone (`ownChanges` on `/api/play`), so no change applies twice.
    func startedOnMac(_ song: Song, remembered: SongMemory?, on player: Player) async {
        if remembered == nil, let playback = macPlayback, playback.shift != 0 || abs(playback.speed - 1) > 0.001 {
            player.adoptRemote(semitones: playback.shift, speed: playback.speed)
        }
        await sendChanges(of: player)
        // A song whose key isn't known waits for it to move to the kept key: a key change of 0 makes the Mac listen.
        if player.keyPending { await mac?.send(.semitones(0)) }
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
                    if MacCopyRule.copiesBehind(output: output, source: song.source, mode: settings.macSongs) {
                        copyBehindStream(song, on: player)
                    }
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

/// Something arrived from the Mac for a play, so the Mac answers and isn't checked.
@MainActor
final class MacArrival {
    var any = false

    nonisolated init() {}
}

/// A request of a play to a Mac, raced against a check of whether the Mac still answers: whichever ends first ends the
/// play, once.
@MainActor
private final class MacOnce<T> {
    var continuation: CheckedContinuation<T, Error>?
    var finished: Bool { continuation == nil }

    func finish(_ result: Result<T, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}
