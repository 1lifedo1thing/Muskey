import Foundation

/// Steps of an end-to-end test against a real Mac, one per launch: `--mac-selftest=<step>` with `--mac-pair=<link>`
/// for `pair` and `--mac-link=<url>` for `download` and `linkdetails`. Each step writes what it saw to Library/Caches/mac-selftest.log
/// and ends with a `DONE <step>` line. The Mac's side is checked from outside, between the steps.
@MainActor
enum MacSelfTest {
    static func startIfAsked() {
        guard let step = value("--mac-selftest=") else { return }
        Task { @MainActor in
            var tries = 0
            while AppModel.shared == nil, tries < 100 {
                tries += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let model = AppModel.shared else { return log("FAIL no model") }
            log("STEP \(step)")
            do {
                try await run(step, model: model, link: MacLink.shared)
            } catch {
                log("FAIL \(error.localizedDescription)")
            }
            log("DONE \(step)")
        }
    }

    private static func value(_ prefix: String) -> String? {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    static var logURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("mac-selftest.log")
    }

    static func log(_ line: String) {
        let text = String(format: "%.3f ", Date().timeIntervalSince1970) + line + "\n"
        print(text, terminator: "")
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: logURL)
        }
    }

    private static func waitUntil(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    private static func describe(_ song: Song) -> String {
        let melody = song.melodyLow.map { low in "\(low)-\(song.melodyHigh ?? 0)" } ?? "-"
        return "\(song.title) | \(song.artist) | \(song.album) | track \(song.trackNumber) disc \(song.discNumber) | "
            + String(format: "%.1f s", song.duration) + " | \(song.size) bytes | key \(song.key ?? "-") | bpm "
            + (song.bpm.map { String(format: "%.1f", $0) } ?? "-") + " | melody \(melody) | hash \(song.contentHash ?? "-")"
    }

    private static func macState(_ link: MacLink) async -> String {
        guard let state: MacWire.State = try? await link.get("/api/state") else { return "no state" }
        return "song \(state.song ?? "-") playing \(state.playing) shift \(state.shift) speed \(state.speed) position "
            + String(format: "%.1f", state.position ?? -1) + " listeners \(state.listeners ?? -1)"
    }

    private static func song(_ title: String, _ model: AppModel, _ link: MacLink) async throws -> Song {
        let songs = try await link.songs()
        model.library.macSongs = songs
        guard let song = songs.first(where: { $0.title == title }) else { throw MacLink.Failure.mac("no song named \(title)") }
        return song
    }

    /// `--mac-selftest=write --mac-song=<title>`: lyrics written by ear for a song of the Mac's folders that no source
    /// has, by the device that the planner picks. `--write-copy` copies the song first, so the iPhone could write them
    /// too; `--write-again` forgets lyrics written before; `--write-anyway` writes a song that a source has, and
    /// compares the heard lines with the source's.
    private static func write(model: AppModel, link: MacLink) async throws {
        guard let title = value("--mac-song=") else { throw MacLink.Failure.mac("no --mac-song") }
        let picked = try await song(title, model, link)
        guard let mac = link.current else { throw MacLink.Failure.noMac }
        _ = await link.probe(mac)
        if model.library.macSongs.isEmpty { await link.refreshSongs() }
        guard let service = model.lyricsService as? LiveLyricsService else { throw MacLink.Failure.mac("no lyrics service") }
        let audio = ProcessInfo.processInfo.arguments.contains("--write-copy") ? try await link.copy(picked) { _ in } : nil
        let key = LyricsCache.key(LiveLyricsService.query(picked))
        if ProcessInfo.processInfo.arguments.contains("--write-again"), service.cache[key]?.kind != .lyrics { service.cache[key] = nil }
        log("song \(describe(picked)) file \(audio?.lastPathComponent ?? "none")")

        let looked = Date()
        let answer = await service.lyrics(for: picked, audio: audio)
        log("sources answered \(String(describing: answer).prefix(120)) in " + String(format: "%.1f s", Date().timeIntervalSince(looked))
            + ", kept as \(service.cache[key]?.kind.rawValue ?? "nothing")")
        var reference: [LyricLine]?
        var saved: LyricsCache.Entry??
        defer { if let saved { service.cache[key] = saved } }
        if case let .ready(lines, credit, estimated) = answer, ProcessInfo.processInfo.arguments.contains("--write-anyway") {
            log("reference: \(lines.count) lines from \(credit ?? "-"), estimated \(estimated)")
            reference = estimated ? nil : lines
            saved = .some(service.cache[key])
            service.cache[key] = LyricsCache.Entry(kind: .notFound)
        }
        guard service.unwritten(for: picked) else {
            log("nothing to write: \(service.cache[key].map { "\($0.kind.rawValue), \($0.written?.count ?? -1) lines written by \($0.writtenBy ?? "-")" } ?? "no answer")")
            return
        }

        let start = Date()
        let watcher = Task { @MainActor in
            var shown = -1
            while !Task.isCancelled {
                let second = Int(Date().timeIntervalSince(start))
                if second % 5 == 0, second != shown {
                    shown = second
                    log("\(second) s: " + (model.lyricsWriteProgress.map { String(format: "%.2f", $0) } ?? "-"))
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        // The progress is kept for the song that plays, which this step doesn't play.
        model.lyricsWriteProgress = nil
        AppModel.lastWriteResult = nil
        await model.writeLyrics(picked, audio: audio)
        watcher.cancel()
        let entry = service.cache[key]
        log("plan \(AppModel.lastWritePlan ?? "-")")
        log("the lyrics face shows \(AppModel.lastWriteResult.map { String(describing: $0).prefix(60) } ?? "-")")
        log("written after " + String(format: "%.1f s", Date().timeIntervalSince(start)) + " by \(entry?.writtenBy ?? "-"): \(entry?.written?.count ?? -1) lines, "
            + "\(entry?.written?.reduce(0) { $0 + $1.text.split(separator: " ").count } ?? 0) words, state \(String(describing: entry?.state ?? .none).prefix(60))")
        for line in entry?.written ?? [] { log(String(format: "  [%6.2f] ", line.time) + line.text) }

        guard let reference, let written = entry?.written, !written.isEmpty else { return }
        // How much of the source's text was heard, word by word, and how far each heard line starts from the nearest
        // line of the source.
        let words = { (lines: [LyricLine]) in lines.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map { LyricsAligner.normalized(String($0)) } }.filter { !$0.isEmpty } }
        var heard = Dictionary(grouping: words(written), by: { $0 }).mapValues(\.count)
        let expected = words(reference)
        let found = expected.filter { word in
            guard let count = heard[word], count > 0 else { return false }
            heard[word] = count - 1
            return true
        }.count
        let starts = reference.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.map(\.time)
        let gaps = written.filter { !$0.text.isEmpty }.compactMap { line in starts.map { abs($0 - line.time) }.min() }.sorted()
        let median = gaps.isEmpty ? 0 : gaps[gaps.count / 2]
        log("against the source: \(found) of \(expected.count) words heard (" + String(format: "%.0f%%", 100 * Double(found) / Double(max(1, expected.count)))
            + "), heard lines start a median " + String(format: "%.2f s", median) + " from a line of the source, \(gaps.filter { $0 < 1 }.count) of \(gaps.count) within 1 s")
        for line in reference { log(String(format: "  ref [%6.2f] ", line.time) + line.text) }
    }

    private static func run(_ step: String, model: AppModel, link: MacLink) async throws {
        switch step {
        case "pair":
            guard let text = value("--mac-pair="), let url = URL(string: text) else { throw MacLink.Failure.mac("no --mac-pair") }
            let mac = try await link.pair(with: url)
            log("paired \(mac.name) id \(mac.id) addresses \(mac.addresses.count) https \(mac.https) port \(mac.port)")
            log("status \(link.status(of: mac)) macs \(link.macs.count) current \(link.current?.name ?? "-")")

        case "status":
            _ = await waitUntil(5) { link.current.map { link.discovery.found[$0.id] != nil } ?? false }
            for mac in link.macs {
                let route = await link.probe(mac)
                let bonjour = link.discovery.found[mac.id].map { "\($0.name) at \($0.host):\($0.port)" } ?? "not found"
                log("mac \(mac.name) status \(link.status(of: mac)) bonjour \(bonjour) route \(route?.base.absoluteString ?? "-") local \(route?.local ?? false)")
            }

        case "library":
            let songs = try await link.songs()
            log("songs \(songs.count)")
            for song in songs.sorted(by: { $0.title < $1.title }) { log("song " + describe(song)) }
            await link.refreshSongs()
            log("library macSongs \(model.library.macSongs.count) albums \(model.library.artists.flatMap(\.albums).count)")
            var seen: Set<String> = []
            for song in songs where seen.insert(song.albumID).inserted {
                let cover = await link.cover(for: song)
                log("cover \(song.artist) / \(song.album): \(cover.map { "\($0.count) bytes" } ?? "none")")
            }

        case "copy":
            let small = try await song("Small Tone", model, link)
            let seconds = link.estimatedSeconds(forBytes: small.size)
            log("small \(small.size) bytes estimate " + String(format: "%.2f s", seconds) + " copies first \(MacCopyRule.copiesFirst(size: small.size, limit: Int64(model.settings.sizeLimitMB) * 1_000_000, seconds: seconds, output: link.output, source: small.source))")
            let start = Date()
            await model.player.play(small, context: .single)
            log("played after " + String(format: "%.2f s", Date().timeIntervalSince(start)) + " streaming \(model.player.streaming) playing \(model.player.isPlaying) activity \(model.player.activity.map { "\($0.title) failed \($0.failed)" } ?? "none")")
            guard let file = link.cachedFile(for: small) else { throw MacLink.Failure.mac("no copy") }
            log("copy \(file.lastPathComponent) hash matches \(ContentHash.of(file) == small.contentHash) kept \(link.isKept(small))")
            log("estimate after the copy " + String(format: "%.2f s", link.estimatedSeconds(forBytes: 10_000_000)) + " for 10 MB")
            try await link.keep(small)
            log("kept \(link.isKept(small)) file \(link.cachedFile(for: small).map { FileManager.default.fileExists(atPath: $0.path) } ?? false)")

        case "stream":
            let big = try await song("Big Tone", model, link)
            // A copy from an earlier run would play without a stream.
            link.cache.remove(big)
            log("big \(big.size) bytes, copy delay \(link.copyDelay) s, output \(link.output)")
            let start = Date()
            Task { await model.player.play(big, context: .single) }
            guard await waitUntil(20, { model.player.song?.id == big.id && model.player.streaming && model.player.isPlaying }) else {
                throw MacLink.Failure.mac("didn't stream: streaming \(model.player.streaming) activity \(String(describing: model.player.activity))")
            }
            log("streaming after " + String(format: "%.2f s", Date().timeIntervalSince(start)) + " mac: " + (await macState(link)))
            // The stream as the engine opens it, read for two seconds.
            let stream = try await link.listen()
            var request = URLRequest(url: stream.url)
            stream.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
            let reader = Task { () -> (Int, Bool) in
                guard let (bytes, _) = try? await URLSession.shared.bytes(for: request) else { return (0, false) }
                var count = 0
                var first: [UInt8] = []
                do {
                    for try await byte in bytes {
                        if first.count < 2 { first.append(byte) }
                        count += 1
                        if Task.isCancelled { break }
                    }
                } catch {}
                return (count, first.count == 2 && first[0] == 0xFF && first[1] & 0xF0 == 0xF0)
            }
            try await Task.sleep(for: .seconds(2))
            log("mac while the stream is open: " + (await macState(link)))
            reader.cancel()
            let (count, adts) = await reader.value
            log("stream read \(count) bytes in 2 s, ADTS \(adts)")
            model.player.setSemitones(2)
            model.player.setSpeed(0.9)
            // The Mac changes the key once it knows the song's key, which can take a listen.
            let sent = Date()
            var applied = false
            while Date().timeIntervalSince(sent) < 30, model.player.streaming {
                if let state: MacWire.State = try? await link.get("/api/state"), state.shift == 2, abs(state.speed - 0.9) < 0.001 {
                    applied = true
                    break
                }
                try await Task.sleep(for: .milliseconds(500))
            }
            log("after +2 and 90%: applied \(applied) after " + String(format: "%.1f s", Date().timeIntervalSince(sent)) + ", mac: " + (await macState(link))
                + " player time " + String(format: "%.1f", model.player.time))
            guard await waitUntil(90, { !model.player.streaming }) else { throw MacLink.Failure.mac("the copy never took over") }
            log("switched to the copy after " + String(format: "%.1f s", Date().timeIntervalSince(start)) + " at " + String(format: "%.1f", model.player.time)
                + " semitones \(model.player.semitones) speed \(model.player.speed) playing \(model.player.isPlaying)")
            try await Task.sleep(for: .seconds(1.5))
            log("mac after the switch: " + (await macState(link)))

        case "output":
            let big = try await song("Big Tone", model, link)
            link.output = .mac
            await model.player.play(big, context: .single)
            _ = await waitUntil(10) { model.player.streaming && model.player.isPlaying }
            log("output mac: streaming \(model.player.streaming) stream output \(String(describing: model.player.streamOutput)) mac: " + (await macState(link)))
            model.player.togglePlay()
            try await Task.sleep(for: .seconds(1.5))
            log("after pause from the iPhone: playing \(model.player.isPlaying) mac: " + (await macState(link)))
            model.player.seek(to: 100)
            try await Task.sleep(for: .seconds(1.5))
            log("after seek to 100: time " + String(format: "%.1f", model.player.time) + " mac: " + (await macState(link)))
            model.player.togglePlay()
            try await Task.sleep(for: .seconds(1.5))
            link.output = .iPhone
            _ = await waitUntil(5) { model.player.streamOutput == .iPhone }
            log("output iPhone: stream output \(String(describing: model.player.streamOutput)) streaming \(model.player.streaming)")
            model.endMacStream()
            model.player.stop()

        case "download":
            guard let text = value("--mac-link="), let url = URL(string: text) else { throw MacLink.Failure.mac("no --mac-link") }
            var last = -1.0
            let file = try await link.download(link: url) { value in
                Task { @MainActor in
                    if value - last >= 0.2 || value >= 1 {
                        last = value
                        log("download " + String(format: "%.0f%%", value * 100))
                    }
                }
            }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            log("downloaded \(file.lastPathComponent) \(size) bytes, in the library \(model.library.localSongs.contains { $0.source.path == file.lastPathComponent })")

        case "linkdetails":
            guard let text = value("--mac-link="), let url = URL(string: text) else { throw MacLink.Failure.mac("no --mac-link") }
            let started = Date()
            let details = try await link.linkDetails(url)
            log(String(format: "link %@ %@ in %.1fs: %@ by %@, %d songs", details.kind.rawValue, details.site, Date().timeIntervalSince(started),
                       details.title, details.artist ?? "-", details.entries?.count ?? 1))
            for entry in (details.entries ?? details.song.map { [$0] } ?? []).prefix(5) {
                log("song \(entry.artist ?? "-") / \(entry.title) \(timeText(entry.duration ?? 0)) \(entry.link)")
            }

        case "sync":
            try await link.sync()
            log("synced folder \(model.settings.syncedFolder ?? "-")")
            for entry in LocalFolder.list(Library.folder, known: [:]) { log("iphone \(entry.path) \(entry.hash)") }
            let remote: MacWire.SyncListing = try await link.get("/api/sync")
            for entry in remote.files { log("mac \(entry.path) \(entry.hash)") }
            for tomb in remote.tombstones { log("mac tombstone \(tomb.path)") }

        case "songs":
            await link.refreshSongs()
            model.face = .songs
            log("songs face with \(model.library.allSongs.count) songs, \(model.library.macSongs.count) from the Mac")

        case "offline":
            // A paired Mac that doesn't answer: how long each step that could ask it takes, what plays, and where the
            // stems are separated. Run with `--mac-no-sync`, after a `pair` step with a link to an address that
            // nothing answers at.
            func ms(_ start: Date) -> String { String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000) }
            for mac in link.macs { log("mac \(mac.name) status at launch \(link.status(of: mac))") }
            var start = Date()
            let songs = (try? await link.songs()) ?? []
            log("songs \(songs.count) in \(ms(start))")
            log("library macSongs \(model.library.macSongs.count)")
            for song in songs { log("song \(song.title) can play \(model.canPlay(song)) copy \(link.cachedFile(for: song) != nil)") }
            if let away = songs.first(where: { !model.canPlay($0) }) {
                start = Date()
                await model.player.play(away, context: .single)
                log("play \(away.title): \(model.player.activity?.title ?? "no activity") in \(ms(start))")
            }
            if let kept = songs.first(where: { link.cachedFile(for: $0) != nil }) {
                start = Date()
                await model.player.play(kept, context: .single)
                log("play \(kept.title): activity \(model.player.activity?.title ?? "none") streaming \(model.player.streaming) "
                    + "playing \(model.player.isPlaying) in \(ms(start))")
                AppModel.lastStemsPlan = nil
                start = Date()
                model.player.setVolume(0, of: .vocals)
                let planned = await waitUntil(15) { AppModel.lastStemsPlan != nil }
                log("stems planned \(planned) in \(ms(start)): \(AppModel.lastStemsPlan ?? "-")")
                model.player.setVolume(1, of: .vocals)
                model.player.engine.pause()
            }
            start = Date()
            await link.freshen(within: StemsPlanner.freshenWait)
            log("freshen in \(ms(start))")
            for mac in link.macs {
                start = Date()
                let status = await link.check(mac)
                log("check \(mac.name): \(status) in \(ms(start))")
            }
            start = Date()
            _ = try? await link.songs()
            log("songs again in \(ms(start))")

        case "gone":
            // A Mac that answered, then stops answering. The test stops the Mac's server after READY and writes the
            // file `gone` next to this log. `--gone=watch` logs when the app learns it without any action, and
            // `--gone=play` plays two of its songs right away, the first one copied, and `--gone=stream` the same with
            // the first one streamed.
            func ms(_ start: Date) -> String { String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000) }
            guard let mac = link.current else { throw MacLink.Failure.noMac }
            _ = await link.probe(mac)
            await link.refreshSongs()
            let songs = model.library.macSongs.filter { $0.macID == mac.id }
            log("status \(link.status(of: mac)) songs \(songs.count)")
            let marker = logURL.deletingLastPathComponent().appendingPathComponent("gone")
            try? FileManager.default.removeItem(at: marker)
            log("READY")
            guard await waitUntil(120, { FileManager.default.fileExists(atPath: marker.path) }) else { throw MacLink.Failure.mac("no marker") }
            let stopped = Date()
            log("the Mac stopped answering")
            if value("--gone=") != "watch", songs.count >= 2 {
                let songs = value("--gone=") == "stream" ? Array(songs.reversed()) : songs
                var start = Date()
                await model.player.play(songs[0], context: .single)
                log("play \(songs[0].title) right away: \(model.player.activity?.title ?? "none") in \(ms(start)), status \(link.status(of: mac))")
                start = Date()
                await model.player.play(songs[1], context: .single)
                log("play \(songs[1].title) next: \(model.player.activity?.title ?? "none") in \(ms(start))")
            } else {
                _ = await waitUntil(60) { link.status(of: mac) == .unreachable }
                log("learned \(link.status(of: mac)) after \(ms(stopped)) without any action")
                if let song = songs.first {
                    let start = Date()
                    await model.player.play(song, context: .single)
                    log("play \(song.title) then: \(model.player.activity?.title ?? "none") in \(ms(start))")
                }
            }

        case "remote":
            guard let mac = link.current else { throw MacLink.Failure.noMac }
            for address in mac.addresses where MacPairing.isName(address) {
                guard let base = MacPairing.base(address, mac: mac) else { continue }
                var request = URLRequest(url: base.appendingPathComponent("api/hello"))
                request.setValue(mac.key, forHTTPHeaderField: MacLink.keyHeader)
                request.timeoutInterval = 8
                do {
                    let (_, response) = try await URLSession.shared.data(for: request)
                    log("name \(base.scheme ?? "-") answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                } catch {
                    log("name \(base.scheme ?? "-") failed: \(error.localizedDescription)")
                }
            }
            let route = await link.probe(mac)
            log("route \(route?.base.absoluteString ?? "-") local \(route?.local ?? false)")
            log("songs \(try await link.songs().count)")

        case "stems":
            // A Mac song named by `--mac-song=`, copied and played on the iPhone, then Vocals off: where the planner
            // separates it, and how long the stems take to play.
            // `--local-song=<file>` plays a song of the iPhone's Muskey folder instead, which the Mac may have to receive.
            let picked: Song
            if let name = value("--local-song=") {
                await model.library.scanLocal()
                guard let local = model.library.localSongs.first(where: { $0.source.path == name }) else { throw MacLink.Failure.mac("no local \(name)") }
                picked = local
            } else {
                guard let title = value("--mac-song=") else { throw MacLink.Failure.mac("no --mac-song") }
                picked = try await song(title, model, link)
                _ = try await link.copy(picked) { _ in }
            }
            guard let mac = link.current else { throw MacLink.Failure.noMac }
            _ = await link.probe(mac)
            if model.library.macSongs.isEmpty { await link.refreshSongs() }
            await model.player.play(picked, context: .single)
            log("playing \(model.player.isPlaying) streaming \(model.player.streaming) file \(model.player.engine.songFile?.lastPathComponent ?? "-")")
            let start = Date()
            model.player.setVolume(0, of: .vocals)
            var fromMac = false
            var shown = -1
            let ready = await waitUntil(900) {
                if model.player.macStems != nil { fromMac = true }
                let second = Int(Date().timeIntervalSince(start))
                if second % 5 == 0, second != shown {
                    shown = second
                    log("\(second) s: \(model.player.stemsState) from the Mac \(model.player.macStems != nil)")
                }
                return model.player.stemsState == .ready
            }
            log("plan \(AppModel.lastStemsPlan ?? "-")")
            log("stems ready \(ready) after " + String(format: "%.1f s", Date().timeIntervalSince(start)) + " from the Mac \(fromMac) state \(model.player.stemsState)")
            let speeds = PhoneStemsSpeed.load()
            log("iPhone speeds gpu \(speeds.gpu) cpu \(speeds.cpu) first stems \(speeds.firstStems)")
            log("stems on the iPhone now \(await model.player.engine.stemsOnDisk())")
            model.player.setVolume(1, of: .vocals)

        case "notes", "lyrics":
            // The same song choice as `stems`, then the notes of `--notes-stem=` (bass by default, of the loop from
            // `--notes-from=` to `--notes-to=` when given), or the lyrics timed by a Mac when the planner picks one.
            // Synced lyrics are made to wait for a timing for the test, and their times are the reference.
            // `--output=mac` plays a Mac's song on the Mac, with no copy on the iPhone: the notes go to a Mac, and the
            // play itself times the lyrics. `--output=stream` streams it to the iPhone instead, with the copy held back
            // by `--mac-copy-delay=`, and shows whether the iPhone timed the lyrics again after the copy arrived.
            let streams = value("--output=") == "stream"
            let onMac = value("--output=") == "mac" || streams
            let sizeLimit = model.settings.sizeLimitMB
            defer { model.settings.sizeLimitMB = sizeLimit }
            let picked: Song
            if let name = value("--local-song=") {
                await model.library.scanLocal()
                guard let local = model.library.localSongs.first(where: { $0.source.path == name }) else { throw MacLink.Failure.mac("no local \(name)") }
                picked = local
            } else {
                guard let title = value("--mac-song=") else { throw MacLink.Failure.mac("no --mac-song") }
                picked = try await song(title, model, link)
                if streams {
                    // A song small enough to be copied first would play from its copy.
                    link.output = .iPhone
                    link.cache.remove(picked)
                    model.settings.sizeLimitMB = 1
                } else if onMac {
                    link.output = .mac
                } else {
                    _ = try await link.copy(picked) { _ in }
                }
            }
            guard let mac = link.current else { throw MacLink.Failure.noMac }
            _ = await link.probe(mac)
            if model.library.macSongs.isEmpty { await link.refreshSongs() }
            guard let service = model.lyricsService as? LiveLyricsService else { throw MacLink.Failure.mac("no lyrics service") }
            let key = LyricsCache.key(LiveLyricsService.query(picked))
            var saved: (entry: LyricsCache.Entry?, kept: Bool) = (nil, false)
            defer { if saved.kept { service.cache[key] = saved.entry } }
            var reference: (lines: [LyricLine], estimated: Bool)?
            func untime() async throws {
                let state = await service.lyrics(for: picked, audio: nil)
                guard case let .ready(lines, credit, estimated) = state else { throw MacLink.Failure.mac("no lyrics for \(picked.title)") }
                log("lyrics \(lines.count) lines from \(credit ?? "-") estimated \(estimated)")
                reference = (lines, estimated)
                saved = (service.cache[key], true)
                service.cache.update(key) { entry in
                    entry.synced = false
                    entry.timed = nil
                    entry.tried = []
                }
            }
            // With the output on the Mac, the play times the lyrics, so they wait for a timing before it.
            if step == "lyrics", onMac { try await untime() }
            let start = Date()
            await model.player.play(picked, context: .single)
            let audio = onMac ? model.fileOnPhone(of: picked) : model.player.engine.songFile
            if onMac, audio != nil { throw MacLink.Failure.mac("\(picked.title) has a copy on the iPhone") }
            if !onMac, audio == nil { throw MacLink.Failure.mac("no file for \(picked.title)") }
            log("playing \(picked.title) file \(audio?.lastPathComponent ?? "none") streaming \(model.player.streaming) output \(link.output) "
                + String(format: "%.1f s", picked.duration))
            if step == "notes" {
                let stem = value("--notes-stem=").flatMap { name in Stem.allCases.first { $0.name.lowercased() == name } } ?? .bass
                let range = value("--notes-from=").flatMap(Double.init).flatMap { from in value("--notes-to=").flatMap(Double.init).map { from ... $0 } }
                var shown = -1
                let outcome = await model.notesFromMac(picked, stem: stem, range: range, audio: audio) { progress in
                    let second = Int(Date().timeIntervalSince(start))
                    if second % 5 == 0, second != shown {
                        shown = second
                        log("\(second) s: " + String(format: "%.2f", progress))
                    }
                }
                let notes: [Note]? = if case let .done(notes) = outcome { notes } else { nil }
                log("plan \(AppModel.lastNotesPlan ?? "-")")
                log("notes from the Mac \(notes != nil) (\(outcome.failed ? "failed" : notes == nil ? "not taken" : "done")) after "
                    + String(format: "%.1f s", Date().timeIntervalSince(start)) + ": \(notes?.count ?? 0) notes, first "
                    + (notes?.prefix(4).map { String(format: "%d@%.2f", $0.pitch, $0.start) }.joined(separator: " ") ?? "-"))
            } else {
                let timed: LyricsState?
                if onMac {
                    var shown = -1
                    var copied = false
                    let done = await waitUntil(900) {
                        let second = Int(Date().timeIntervalSince(start))
                        if second % 10 == 0, second != shown {
                            shown = second
                            log("\(second) s: timing on a Mac \(model.macLyricsTiming.contains(picked.id)) streaming \(model.player.streaming)")
                        }
                        if streams, !copied, !model.player.streaming {
                            copied = true
                            log("copy playing after " + String(format: "%.1f s", Date().timeIntervalSince(start)) + ", timing on a Mac \(model.macLyricsTiming.contains(picked.id))")
                        }
                        if case .ready(_, _, false) = model.lyrics { return true }
                        return false
                    }
                    timed = done ? model.lyrics : nil
                } else {
                    try await untime()
                    timed = await model.timeLyricsOnMac(picked, audio: audio)
                }
                log("plan \(AppModel.lastLyricsPlan ?? "-")")
                log("lyrics from the Mac \(timed != nil) after " + String(format: "%.1f s", Date().timeIntervalSince(start)) + " by \(service.cache[key]?.timedBy ?? "-")"
                    + ", ways tried \(service.cache[key]?.tried ?? [])")
                if let reference, !reference.estimated, case let .ready(found, _, _)? = timed, found.count == reference.lines.count {
                    // How far the fitted times are from the synced ones, over the lines with words.
                    let gaps = zip(found, reference.lines).filter { !$1.text.trimmingCharacters(in: .whitespaces).isEmpty }.map { abs($0.time - $1.time) }
                        .sorted()
                    let median = gaps.isEmpty ? 0 : gaps[gaps.count / 2]
                    log("against the synced times: median " + String(format: "%.2f s", median) + ", \(gaps.filter { $0 < 1 }.count) of \(gaps.count) lines within 1 s")
                }
            }
            // The Mac's speakers stop playing the song.
            if onMac { model.endMacStream() }

        case "write":
            try await write(model: model, link: link)

        default:
            throw MacLink.Failure.mac("no step named \(step)")
        }
    }
}
