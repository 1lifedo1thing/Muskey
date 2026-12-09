import Accelerate
import AVFoundation
import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Engine")

/// The C++ core of the engine (ios_engine.cpp), which the audio thread of an AVAudioSourceNode renders, or a test
/// renders by hand.
final class EngineCore: @unchecked Sendable {
    let pointer: OpaquePointer

    init() { pointer = me_create(engineRate) }
    deinit { me_destroy(pointer) }

    var state: MEState { me_state(pointer) }

    /// The core's state in Swift types, for code outside this module, such as the tests.
    struct Snapshot {
        var position: Double
        var playing: Bool
        var streaming: Bool
        var waiting: Bool
        var stemsPlaying: Bool
        var ends: UInt32
        var spins: UInt32
        var underruns: UInt64
        var renders: UInt64
    }

    var snapshot: Snapshot {
        let s = state
        return Snapshot(position: s.position / engineRate, playing: s.playing != 0, streaming: s.streaming != 0, waiting: s.waiting != 0,
                        stemsPlaying: s.stemsPlaying != 0, ends: s.ends, spins: s.spins, underruns: s.underruns, renders: s.renders)
    }

    /// Renders `frames` by hand, as the audio thread would, for tests and offline checks.
    func render(_ frames: Int) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: frames), right = [Float](repeating: 0, count: frames)
        var done = 0
        while done < frames {
            let n = min(512, frames - done)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    me_render(pointer, l.baseAddress! + done, r.baseAddress! + done, UInt32(n), 0)
                }
            }
            done += n
        }
        return (left, right)
    }
}

/// The iPhone's audio engine: Muskey Player's sound on the Mac, with the song decoded into memory, varispeed and Rubber
/// Band's R3 for key and tempo, the separated instruments mixed into the song, and the Mac's phone stream.
@MainActor
final class LiveEngine: AudioEngine {
    enum Output {
        /// An AVAudioEngine plays the core through the audio session.
        case device
        /// Nothing plays it: a test calls `core.render`.
        case manual
    }

    let core = EngineCore()
    let playhead = Playhead()
    let output: Output
    private var engine: AVAudioEngine?
    private var outputVolume: Float = 1
    private(set) var song: SongBuffer? {
        // The scale of the waveform is kept by the song's identity, which a later song can take over.
        didSet { if song !== oldValue { waveScale = nil } }
    }
    private(set) var reader: StreamReader?
    private(set) var stems: StemsController?
    private var stemsFailure: String?
    private var stemsTask: Task<Void, Never>?
    private var streamDuration: TimeInterval = 0
    private(set) var semitones = 0.0
    private(set) var speed = 1.0
    private(set) var volumes = [Float](repeating: 1, count: Stem.allCases.count)
    private var loop: ClosedRange<TimeInterval>?
    private var wantsPlay = false { didSet { if wantsPlay, !oldValue { wakePoller() } } }
    private var resumeAfterInterruption = false
    private var lastEnds: UInt32 = 0
    private var pending: (seeks: UInt32, renders: UInt64, time: TimeInterval)? { didSet { if pending != nil { wakePoller() } } }
    /// The poller is in its one-second sleep of a stopped output; a play or a seek wakes it at once.
    private var pollerSleepsLong = false
    private var generation = 0
    /// The player's song that the engine's song was loaded for.
    private var songID: String?
    private var poller: Task<Void, Never>?
    private var quietSince: Date?
    private var published: (playing: Bool, stems: StemsState, duration: TimeInterval) = (false, .none, 0)
    private var observers: [NSObjectProtocol] = []

    var onEnd: (() -> Void)?
    var onChange: (() -> Void)?
    /// Where the model store keeps a downloaded model.
    var modelLocation: (ModelKind) -> URL? = { kind in AppModel.shared?.models?.url(of: kind) }
    /// The key of the song that loads, under which its stems are kept: the song's memory key, so a song copied
    /// from the Mac again finds the stems separated before.
    var stemsKey: () -> String? = { AppModel.shared?.player.song?.memoryKey }
    /// The song that the player shows.
    var shownSong: () -> String? = { AppModel.shared?.player.song?.id }

    init(output: Output = .device) {
        self.output = output
        lastEnds = core.state.ends
        if output == .device { observeSession() }
        startPolling()
    }

    // MARK: Loading

    func load(_ url: URL) async throws -> TimeInterval {
        generation += 1
        let current = generation
        let buffer = try await Task.detached { try SongBuffer(url: url) }.value
        guard current == generation else {
            buffer.cancel()
            throw CancellationError()
        }
        stopStream()
        retireStems()
        let old = song
        song = buffer
        songID = shownSong()
        wantsPlay = false
        loop = nil
        me_set_loop(core.pointer, 0, 0)
        me_load_song(core.pointer, buffer.pointer, 0)
        pending = (me_seeks_asked(core.pointer), core.state.renders, 0)
        playhead.set(0, awaiting: false, speed: speed)
        resetStemVolumes()
        retire(old)
        // A second of the song is there before it plays, so it starts with sound.
        await buffer.wait(for: Int(engineRate))
        if let error = buffer.error, buffer.decoded == 0 { throw error }
        publish()
        indexCachedStems(of: buffer)
        return buffer.duration
    }

    /// Stems separated before, kept in the cache, are found by the lyrics timing and the notes before they are opened.
    private func indexCachedStems(of buffer: SongBuffer) {
        let key = stemsKey()
        Task.detached {
            await buffer.waitUntilFinished()
            guard buffer.error == nil else { return }
            let url = StemsCacheFile.url(key: key ?? Self.fileKey(buffer.url), frames: buffer.frames)
            if FileManager.default.fileExists(atPath: url.path) { StemsIndex.add(url, for: buffer.url) }
        }
    }

    private func indexStems() {
        guard let stems, let song, stems.complete, !StemsIndex.has(stems.file.url),
              FileManager.default.fileExists(atPath: stems.file.url.path) else { return }
        StemsIndex.add(stems.file.url, for: song.url)
    }

    func loadStream(_ url: URL, headers: [String: String]) async throws {
        generation += 1
        stopStream()
        retireStems()
        let old = song
        song = nil
        wantsPlay = false
        loop = nil
        me_set_loop(core.pointer, 0, 0)
        me_load_stream(core.pointer, 0)
        me_stream_set_clock_speed(core.pointer, speed)
        pending = (me_seeks_asked(core.pointer), core.state.renders, 0)
        streamDuration = AppModel.shared?.player.song?.duration ?? 0
        resetStemVolumes()
        retire(old)
        let reader = StreamReader(core: core, url: url, headers: headers)
        self.reader = reader
        do {
            try await reader.start()
        } catch {
            if self.reader === reader { self.reader = nil }
            throw error
        }
        publish()
    }

    func switchToFile(_ url: URL, at time: TimeInterval) async throws {
        guard reader != nil else {
            _ = try await load(url)
            seek(to: time)
            return
        }
        let current = generation
        let buffer = try await Task.detached { try SongBuffer(url: url) }.value
        // The song is decoded a little past the place that plays before the switch.
        await buffer.wait(for: Int((max(time, currentTime) + 10) * engineRate))
        guard current == generation, reader != nil else {
            buffer.cancel()
            throw CancellationError()
        }
        let offset = await Self.alignment(core: core, song: buffer, expected: time, clockSpeed: speed)
        guard current == generation, reader != nil else { throw CancellationError() }
        let old = song
        song = buffer
        songID = shownSong()
        if wantsPlay {
            me_switch_to_song(core.pointer, buffer.pointer, offset)
            // The core crosses over once the song plays the stream's moment; the stream stops after it.
            for _ in 0 ..< 100 where core.state.streaming != 0 {
                try? await Task.sleep(for: .milliseconds(50))
            }
        } else {
            var position = 0.0
            _ = me_stream_read_index(core.pointer, &position)
            let start = max(0, position + offset)
            me_load_song(core.pointer, buffer.pointer, start)
            pending = (me_seeks_asked(core.pointer), core.state.renders, start / engineRate)
        }
        guard current == generation else { return }
        stopStream()
        retire(old)
        applyLoop()
        publish()
    }

    /// The song frame minus the stream frame of the same sound: the stream heard last, matched in the song around where
    /// the app says it is. A stream that the Mac changes doesn't match the song, and keeps the place that the app gave.
    private static func alignment(core: EngineCore, song: SongBuffer, expected time: TimeInterval, clockSpeed: Double) async -> Double {
        var streamPosition = 0.0
        let readIndex = me_stream_read_index(core.pointer, &streamPosition)
        let expected = time * engineRate - streamPosition
        guard clockSpeed == 1 else { return expected }
        let length = Int(engineRate * 1.5)
        guard readIndex > UInt64(length) else { return expected }
        var left = [Float](repeating: 0, count: length), right = [Float](repeating: 0, count: length)
        let copied = me_stream_copy(core.pointer, readIndex - UInt64(length), &left, &right, length)
        guard copied == length else { return expected }
        let referenceStart = streamPosition - Double(length)
        return await Task.detached {
            let reference = vDSP.add(left, right)
            let center = Int(referenceStart + expected)
            // A Mac's stream runs behind the place that it reports, and further behind just after a song starts there.
            let reach = Int(engineRate * 5)
            let from = max(0, center - reach), to = min(song.decoded, center + reach + length)
            guard to - from > length else { return expected }
            let region = vDSP.add(UnsafeBufferPointer(start: song.left + from, count: to - from),
                                  UnsafeBufferPointer(start: song.right + from, count: to - from))
            guard let match = Alignment.find(reference, in: region) else {
                log.info("stream: the stream isn't in the song around \(time, format: .fixed(precision: 1)) s, so the song starts there")
                return expected
            }
            let offset = Double(from + match) - referenceStart
            log.info("stream: the song plays \((offset - expected) / engineRate, format: .fixed(precision: 3)) s from the place given")
            return offset
        }.value
    }

    private func stopStream() {
        reader?.stop()
        reader = nil
    }

    /// Frees a song once no render can still read it.
    private func retire(_ old: SongBuffer?) {
        guard let old else { return }
        old.cancel()
        let core = core
        Task.detached {
            me_quiesce(core.pointer)
            _ = old
        }
    }

    private func retireStems() {
        stemsTask?.cancel()
        stemsTask = nil
        stemsFailure = nil
        me_stems_enable(core.pointer, 0)
        me_set_stems(core.pointer, nil)
        guard let old = stems else { return }
        stems = nil
        StemsIndex.setLive(nil, for: nil)
        old.stop()
        let core = core
        Task.detached {
            me_quiesce(core.pointer)
            _ = old
        }
    }

    // MARK: Playing

    func play() {
        guard song != nil || reader != nil else { return }
        if let song, song.finished, currentTime >= song.duration - 0.05 { seek(to: 0) }
        wantsPlay = true
        me_play(core.pointer, 1)
        startOutput()
        publish()
    }

    func pause() {
        wantsPlay = false
        resumeAfterInterruption = false
        me_play(core.pointer, 0)
        publish()
    }

    func seek(to time: TimeInterval) {
        let target = max(0, duration > 0 ? min(time, duration) : time)
        me_seek(core.pointer, target * engineRate)
        pending = (me_seeks_asked(core.pointer), core.state.renders, target)
        playhead.set(Int(target * engineRate), awaiting: false, speed: speed)
        onChange?()
    }

    var currentTime: TimeInterval {
        let state = core.state
        if let pending {
            if Int32(bitPattern: state.seeksDone &- pending.seeks) >= 0, state.renders > pending.renders + 1 {
                self.pending = nil
            } else {
                return pending.time
            }
        }
        var frames = state.position
        if state.framesPerSecond > 0, state.hostTime > 0, output == .device {
            frames += (Self.sinceRender(state.hostTime) - outputLatency) * state.framesPerSecond
        }
        return max(0, frames / engineRate)
    }

    var outputMeter: OutputMeter {
        let state = core.state
        // The output frame that is heard now: the one that played at hostTime, then the frames since, less the time
        // that the output takes to be heard.
        var frame = Double(state.hostFrame)
        if state.hostTime > 0, output == .device {
            frame += (Self.sinceRender(state.hostTime) - outputLatency) * engineRate
        }
        let meter = me_meter(core.pointer, frame)
        // Decibels from −48 to 0 dBFS, as the instruments' rings show them.
        let level = meter.level > 0 ? max(0, min(1, (20 * log10(meter.level) + 48) / 48)) : 0
        return OutputMeter(level: level, pulse: meter.pulse)
    }

    /// The seconds since the output rendered the buffer of `hostTime`. Buffers come every few hundredths of a second
    /// while the output runs. When they stop (iOS took the audio for dictation or a call, or the song was paused from
    /// the lock screen while the output stopped), the time stays where the last buffer left it.
    private nonisolated static func sinceRender(_ hostTime: UInt64) -> TimeInterval {
        min(seconds(since: hostTime), 0.5)
    }

    private nonisolated static func seconds(since hostTime: UInt64) -> TimeInterval {
        let now = mach_absolute_time()
        return now >= hostTime ? AVAudioTime.seconds(forHostTime: now - hostTime) : -AVAudioTime.seconds(forHostTime: hostTime - now)
    }

    /// The output's latency, which the playhead and the waveform's motion need on every frame: read from the audio
    /// session twice a second, which is soon enough after headphones are connected.
    private var outputLatency: TimeInterval {
        let now = mach_absolute_time()
        if latencyRead.at == 0 || Self.seconds(since: latencyRead.at) > 0.5 {
            latencyRead = (AVAudioSession.sharedInstance().outputLatency, now)
        }
        return latencyRead.value
    }

    private var latencyRead: (value: TimeInterval, at: UInt64) = (0, 0)

    var duration: TimeInterval { song?.duration ?? streamDuration }
    var isPlaying: Bool { wantsPlay }

    func setSemitones(_ semitones: Double) {
        self.semitones = max(-12, min(12, semitones))
        me_set_semitones(core.pointer, Float(self.semitones))
        // Now Playing shows the key shift on the album line.
        publish()
    }

    func setSpeed(_ speed: Double) {
        self.speed = max(0.5, min(1.5, speed))
        me_set_speed(core.pointer, self.speed)
        // A stream is the Mac's sound: its clock follows the speed that the Mac plays at.
        if reader != nil { me_stream_set_clock_speed(core.pointer, self.speed) }
        // Now Playing moves its elapsed time at the speed.
        publish()
    }

    func setLoop(_ range: ClosedRange<TimeInterval>?) {
        loop = range
        applyLoop()
    }

    private func applyLoop() {
        if let loop, loop.upperBound > loop.lowerBound {
            me_set_loop(core.pointer, loop.lowerBound * engineRate, loop.upperBound * engineRate)
        } else {
            me_set_loop(core.pointer, 0, 0)
        }
    }

    var stemsArrivedAt: TimeInterval? {
        let state = core.state
        return state.stemsArrived != 0 ? state.stemsAwaitedFrame / engineRate : nil
    }

    var stemsHeard: Bool { core.state.stemsPlaying != 0 }

    func stemsRestart(from asked: TimeInterval) -> TimeInterval? {
        guard let stems, let latest = latestKeepingUp(stems, from: asked) else { return nil }
        let target = min(max(asked, currentTime - 5), latest)
        return target >= asked - 0.05 ? target : nil
    }

    var stemsWaitProgress: Double? {
        let state = core.state
        guard state.stemsAwaiting != 0, let stems, !stems.complete else { return nil }
        guard let pace = stems.pace else { return 0 }
        let asked = state.stemsAwaitedFrame / engineRate
        let lead = Double(stems.firstMissing(from: Int(state.stemsAwaitedFrame))) / engineRate - asked
        let needed = Self.leadNeeded(remaining: Double(stems.frames) / engineRate - asked, ratio: pace / max(0.5, speed))
        return max(0, min(1, lead / needed))
    }

    /// The seconds of stems that must be separated ahead of the song, for the song to play `remaining` seconds to its
    /// end while the separation goes `ratio` times as fast as the song: 2 seconds where the separation is well ahead,
    /// and the part that it can't catch up with where it is slower than the song.
    private static func leadNeeded(remaining: TimeInterval, ratio: Double) -> TimeInterval {
        if ratio >= 1.25 { return 2 }
        if ratio >= 1 { return 3 }
        return min(remaining, max(0, remaining) * (1 - ratio) + 3)
    }

    /// The latest moment after `asked` from which the stems separated so far play to the end of the song without the
    /// song catching up with the separation. Nil while there is none.
    private func latestKeepingUp(_ stems: StemsController, from asked: TimeInterval) -> TimeInterval? {
        if stems.complete { return .infinity }
        let duration = Double(stems.frames) / engineRate
        let frontier = Double(stems.firstMissing(from: Int(asked * engineRate))) / engineRate
        if frontier >= duration - 0.05 { return frontier }
        guard let pace = stems.pace else { return nil }
        let ratio = pace / max(0.5, speed)
        if ratio >= 1 { return frontier - Self.leadNeeded(remaining: duration - asked, ratio: ratio) }
        // From x, the stems last while frontier - x >= (duration - x) * (1 - ratio) + 3.
        let latest = (frontier - duration * (1 - ratio) - 3) / ratio
        return latest >= asked ? latest : nil
    }

    func rewindToStart() {
        guard song != nil else { return }
        me_rewind(core.pointer, 0)
        wantsPlay = true
        pending = nil
        startOutput()
        publish()
    }

    // MARK: Instruments

    func setStemVolumes(_ volumes: [Stem: Float]) {
        for (stem, volume) in volumes where stem.rawValue < self.volumes.count {
            self.volumes[stem.rawValue] = max(0, min(1.5, volume))
            me_stems_set_volume(core.pointer, Int32(stem.rawValue), self.volumes[stem.rawValue])
        }
        // The song plays whole while every instrument is at its own volume, which sounds a little better than its stems.
        me_stems_enable(core.pointer, self.volumes.contains { abs($0 - 1) > 0.001 } ? 1 : 0)
        onChange?()
    }

    private func resetStemVolumes() {
        volumes = [Float](repeating: 1, count: Stem.allCases.count)
        for i in volumes.indices { me_stems_set_volume(core.pointer, Int32(i), 1) }
        me_stems_enable(core.pointer, 0)
    }

    func separateStems() {
        // A separation that failed is tried again, with the instruments at the volumes that they had.
        if stems?.failure != nil || stemsFailure != nil, stemsTask == nil {
            retireStems()
            me_stems_enable(core.pointer, volumes.contains { abs($0 - 1) > 0.001 } ? 1 : 0)
        }
        guard stems == nil, stemsTask == nil, let song else { return }
        stemsFailure = nil
        let current = generation
        let key = stemsKey()
        let instruments = modelLocation(.instruments), winds = modelLocation(.winds)
        let playhead = playhead
        let asked = Date()
        stemsTask = Task { @MainActor [weak self] in
            await song.waitUntilFinished()
            let result = await Task.detached { () -> Result<StemsController, Error> in
                do {
                    let frames = song.frames
                    let url = StemsCacheFile.url(key: key ?? Self.fileKey(song.url), frames: frames)
                    if let file = try? StemsCacheFile(opening: url), file.frames == frames {
                        return .success(StemsController(file: file, playhead: playhead))
                    }
                    if StemsController.fakeSeparation == nil {
                        guard try StemModelFiles.compiled(.instruments, from: instruments) != nil else { throw StemModelError.missing }
                    }
                    let file = try StemsCacheFile(creating: url, frames: frames)
                    return .success(StemsController(separating: song, into: file, playhead: playhead, instruments: instruments, winds: winds,
                                                    asked: asked))
                } catch {
                    return .failure(error)
                }
            }.value
            // Stems from the Mac that arrived meanwhile cancel this task, and stay.
            guard let self, current == self.generation, self.song === song, !Task.isCancelled else {
                if case let .success(controller) = result { controller.stop() }
                return
            }
            self.stemsTask = nil
            switch result {
            case let .success(controller):
                self.stems = controller
                me_set_stems(self.core.pointer, controller.pointer)
                StemsIndex.setLive(controller, for: song.url)
                self.indexStems()
            case let .failure(error):
                self.stemsFailure = error.localizedDescription
            }
            self.publish()
        }
        publish()
    }

    /// A key for a file whose song isn't known: its path, size and date.
    nonisolated static func fileKey(_ url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = attributes?[.size] as? Int ?? 0
        let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(size)|\(date)"
    }

    func useStems(at url: URL) {
        guard let song, let file = try? StemsCacheFile(opening: url) else {
            stemsFailure = "The stems from the Mac couldn't be read"
            publish()
            return
        }
        // Stems of another song, or of another version of it.
        guard abs(file.frames - song.frames) <= Int(engineRate) else {
            stemsFailure = "The stems from the Mac belong to another song"
            publish()
            return
        }
        let enabled = volumes.contains { abs($0 - 1) > 0.001 }
        retireStems()
        let controller = StemsController(file: file, playhead: playhead)
        stems = controller
        me_set_stems(core.pointer, controller.pointer)
        StemsIndex.add(url, for: song.url)
        for (i, volume) in volumes.enumerated() { me_stems_set_volume(core.pointer, Int32(i), volume) }
        me_stems_enable(core.pointer, enabled ? 1 : 0)
        publish()
    }

    func stemsOnDisk() async -> Bool {
        guard let song else { return false }
        if let stems, stems.complete { return true }
        // The file of the stems is named by the song's length, which is known once the song is decoded. A song
        // that takes longer than two seconds counts as one without stems.
        let key = stemsKey()
        for _ in 0 ..< 40 where !song.finished { try? await Task.sleep(for: .milliseconds(50)) }
        guard song.finished, song.error == nil else { return false }
        if StemsIndex.find(song.url) != nil { return true }
        let url = StemsCacheFile.url(key: key ?? Self.fileKey(song.url), frames: song.frames)
        return FileManager.default.fileExists(atPath: url.path)
    }

    var songFile: URL? { song?.url }

    var stemsState: StemsState {
        if let stemsFailure { return .failed(stemsFailure) }
        if let stems {
            if let failure = stems.failure { return .failed(failure) }
            return stems.complete ? .ready : .separating(progress: stems.progress)
        }
        return stemsTask != nil ? .separating(progress: 0) : .none
    }

    func stemLevel(_ stem: Stem) -> Float {
        let rms = me_stems_level(core.pointer, Int32(stem.rawValue))
        guard rms > 0 else { return 0 }
        // Decibels from −48 to 0 dBFS, which is how loud the rings move.
        return max(0, min(1, (20 * log10(rms) + 48) / 48))
    }

    // MARK: Waveforms

    func waveform(bins: Int) async -> [Float] {
        guard bins > 0, let song = await songToDraw() else { return [] }
        await song.waitUntilFinished()
        let (levels, scale) = await Task.detached { Self.waveLevels(song, bins: bins) }.value
        if self.song === song { waveScale = (ObjectIdentifier(song), scale) }
        return levels
    }

    /// The scale of the song's waveform, which the instruments' lanes share, and the song it belongs to.
    private var waveScale: (song: ObjectIdentifier, scale: WaveLevels.Scale?)?

    /// The player asks for the waveform as soon as it shows a song, before the engine opens it, and while a stream plays
    /// the song is the file that the stream switches to later.
    private func songToDraw() async -> SongBuffer? {
        while !Task.isCancelled {
            if let song, songID == shownSong() { return song }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// The bars of the whole song, from the loudness of each part of it (see WaveLevels), and the scale they share
    /// with the instruments' lanes.
    nonisolated static func waveLevels(_ song: SongBuffer, bins: Int) -> (levels: [Float], scale: WaveLevels.Scale?) {
        let frames = song.decoded
        guard frames > 0 else { return ([], nil) }
        let squares = WaveLevels.meanSquares([song.left, song.right].map { UnsafePointer($0) }, frames: frames, bins: bins)
        return WaveLevels.song(squares, rate: Double(bins) * engineRate / Double(frames))
    }

    func waveform(of instruments: [Stem], bins: Int) async -> [Float] {
        guard let song, let stems, bins > 0, !instruments.isEmpty else { return [] }
        await song.waitUntilFinished()
        let known = waveScale.flatMap { $0.song == ObjectIdentifier(song) ? $0.scale : nil }
        return await Task.detached {
            // On the song's scale, so the instruments' lanes compare with the song and with each other.
            let scale = known ?? Self.waveLevels(song, bins: bins).scale
            let rate = Double(bins) * engineRate / Double(max(1, stems.frames))
            return WaveLevels.lane(stems.meanSquares(of: instruments, bins: bins), rate: rate, song: scale)
        }.value
    }

    // MARK: Output

    /// Calls `handler` on the audio thread with the peak of each buffer that the output plays, for the launch check.
    func meterOutput(_ handler: @escaping @Sendable (Float) -> Void) {
        guard output == .device else { return }
        if engine == nil { engine = makeEngine() }
        guard let mixer = engine?.mainMixerNode else { return }
        mixer.removeTap(onBus: 0)
        mixer.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
            guard let data = buffer.floatChannelData else { return }
            var peak: Float = 0
            for c in 0 ..< Int(buffer.format.channelCount) {
                var value: Float = 0
                vDSP_maxmgv(data[c], 1, &value, vDSP_Length(buffer.frameLength))
                peak = max(peak, value)
            }
            handler(peak)
        }
    }

    private func startOutput() {
        guard output == .device else { return }
        quietSince = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setActive(true)
            if engine == nil { engine = makeEngine() }
            if let engine, !engine.isRunning { try engine.start() }
        } catch {
            log.error("engine: the output couldn't start: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setOutputVolume(_ volume: Float) {
        outputVolume = max(0, min(1, volume))
        engine?.mainMixerNode.outputVolume = outputVolume
    }

    private func makeEngine() -> AVAudioEngine {
        let engine = AVAudioEngine()
        engine.mainMixerNode.outputVolume = outputVolume
        let format = AVAudioFormat(standardFormatWithSampleRate: engineRate, channels: 2)!
        let node = Self.sourceNode(core, format: format)
        engine.attach(node)
        try? engine.connectNode(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        return engine
    }

    /// The audio thread's block: it only hands the buffers to the core, which takes no lock and allocates nothing.
    private nonisolated static func sourceNode(_ core: EngineCore, format: AVAudioFormat) -> AVAudioSourceNode {
        let pointer = core.pointer
        return AVAudioSourceNode(format: format) { _, timestamp, frameCount, data -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(data)
            guard buffers.count >= 2, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let host = timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : 0
            me_render(pointer, left, right, frameCount, host)
            return noErr
        }
    }

    // MARK: State

    private func startPolling() {
        poller = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let busy = self?.tick() ?? false
                // Once the output has stopped after a pause, nothing changes until the next play or seek, which wake
                // the poller: a check every second is enough, and the iPhone wakes four times less.
                let stopped = !busy && (self.map { !$0.wantsPlay && $0.engine?.isRunning != true } ?? true)
                self?.pollerSleepsLong = stopped
                try? await Task.sleep(for: .milliseconds(busy ? 50 : stopped ? 1000 : 250), tolerance: .milliseconds(busy ? 10 : 100))
                if self == nil { return }
            }
        }
    }

    private func wakePoller() {
        guard pollerSleepsLong else { return }
        pollerSleepsLong = false
        poller?.cancel()
        startPolling()
    }

    /// Takes the core's news: an end, the stems that came, and the moment heard for the stems' threads. Returns
    /// whether anything moves.
    private func tick() -> Bool {
        let state = core.state
        if state.ends != lastEnds {
            lastEnds = state.ends
            wantsPlay = false
            publish()
            onEnd?()
        }
        playhead.set(Int(currentTime * engineRate), awaiting: state.stemsAwaiting != 0, awaited: Int(state.stemsAwaitedFrame), speed: speed)
        // The output stops a while after a pause, which saves the battery; the core keeps its place.
        if output == .device, !wantsPlay, state.playing == 0, let engine, engine.isRunning {
            if let quietSince {
                if Date().timeIntervalSince(quietSince) > 5 { engine.pause() }
            } else {
                quietSince = Date()
            }
        }
        let stemsState = stemsState
        if stemsState == .ready { indexStems() }
        if stemsState != published.stems || duration != published.duration || wantsPlay != published.playing { publish() }
        if case .separating = stemsState { return true }
        return wantsPlay || pending != nil
    }

    private func publish() {
        published = (wantsPlay, stemsState, duration)
        onChange?()
    }

    // MARK: Audio session

    private func observeSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            SeparationLimits.setBackground(true)
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            SeparationLimits.setBackground(false)
        })
        // A call, an alarm or another app's audio took the session: the song pauses, and plays again when iOS says so.
        observers.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { [weak self] note in
            let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
            MainActor.assumeIsolated {
                guard let self, context?.source != .app else { return }
                let was = self.wantsPlay
                self.pause()
                self.resumeAfterInterruption = was
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.resumptionRecommendationNotification, object: nil, queue: .main) { [weak self] note in
            let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
            MainActor.assumeIsolated {
                guard let self else { return }
                if context?.recommendation == .shouldResume, self.resumeAfterInterruption { self.play() }
                self.resumeAfterInterruption = false
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated {
                // Headphones unplugged: the song doesn't go on out of the speaker.
                if reason == .oldDeviceUnavailable, self?.wantsPlay == true { self?.pause() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.servicesReset() }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let engine = note.object as? AVAudioEngine, engine === self.engine else { return }
                // The output changed (another route or rate): the engine stopped and starts again if it played.
                if self.wantsPlay { self.startOutput() }
            }
        })
    }

    /// The media services restarted: every audio object is gone, so the engine is made again.
    private func servicesReset() {
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        if wantsPlay { startOutput() }
    }
}

/// Finds where a short reference sits in a longer region: a normalized cross-correlation at a quarter of the rate,
/// then at the full rate around its peak.
/// The stems files that are whole, by the song file they were separated from, for `StemsLookup`: lyrics are timed on
/// the vocals and Transcribe hears one instrument once a song's stems are there.
enum StemsIndex {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var files: [String: URL] = [:]

    private static func key(_ audio: URL) -> String { audio.standardizedFileURL.resolvingSymlinksInPath().path }

    static func add(_ stems: URL, for audio: URL) { lock.withLock { files[key(audio)] = stems } }
    static func has(_ stems: URL) -> Bool { lock.withLock { files.values.contains(stems) } }

    static func find(_ audio: URL) -> URL? {
        guard let url = lock.withLock({ files[key(audio)] }) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The stems that the iPhone separates now, with the song file they come from. Transcribe reads a loop from them
    /// once that part is separated, before the whole song is.
    private nonisolated(unsafe) static var live: (key: String, controller: StemsController)?

    static func setLive(_ controller: StemsController?, for audio: URL?) {
        lock.withLock { live = controller.flatMap { c in audio.map { (key($0), c) } } }
    }

    /// The stems of `audio` with every stem separated from frame `from` up to `to`: the whole file, or the one that the
    /// iPhone still writes.
    static func find(_ audio: URL, from: Int, to: Int) -> URL? {
        if let whole = find(audio) { return whole }
        guard let live = lock.withLock({ live }), live.key == key(audio), live.controller.ready(from: from, to: to) else { return nil }
        return live.controller.file.onDisk
    }
}

enum Alignment {
    static func find(_ reference: [Float], in region: [Float], threshold: Float = 0.6) -> Int? {
        let step = 4
        let coarseReference = decimate(reference, by: step), coarseRegion = decimate(region, by: step)
        guard let coarse = best(coarseReference, in: coarseRegion, from: 0, to: coarseRegion.count - coarseReference.count),
              coarse.score >= threshold * 0.8 else { return nil }
        let center = coarse.offset * step
        guard let fine = best(reference, in: region, from: max(0, center - step * 4), to: min(region.count - reference.count, center + step * 4)),
              fine.score >= threshold else { return nil }
        return fine.offset
    }

    private static func best(_ reference: [Float], in region: [Float], from: Int, to: Int) -> (offset: Int, score: Float)? {
        let n = reference.count
        guard n > 0, to >= from, from >= 0, to + n <= region.count else { return nil }
        let lags = to - from + 1
        var products = [Float](repeating: 0, count: lags)
        region.withUnsafeBufferPointer { r in
            vDSP_conv(r.baseAddress! + from, 1, reference, 1, &products, 1, vDSP_Length(lags), vDSP_Length(n))
        }
        let referenceEnergy = vDSP.sumOfSquares(reference)
        guard referenceEnergy > 1e-9 else { return nil }
        // The energy of each window of the region, by a running sum of squares.
        let squares = vDSP.square(Array(region[from ..< (to + n)]))
        var energy = vDSP.sum(squares[0 ..< n])
        var bestOffset = 0
        var bestScore: Float = -1
        for lag in 0 ..< lags {
            if lag > 0 { energy += squares[lag + n - 1] - squares[lag - 1] }
            let score = energy > 1e-9 ? products[lag] / sqrt(referenceEnergy * energy) : 0
            if score > bestScore {
                bestScore = score
                bestOffset = lag
            }
        }
        return (from + bestOffset, bestScore)
    }

    private static func decimate(_ samples: [Float], by step: Int) -> [Float] {
        stride(from: 0, to: samples.count - step + 1, by: step).map { i in
            var sum: Float = 0
            for k in 0 ..< step { sum += samples[i + k] }
            return sum / Float(step)
        }
    }
}
