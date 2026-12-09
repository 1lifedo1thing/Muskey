import AVFoundation
import Foundation

extension LiveServices {
    static func engine() -> AudioEngine {
        let engine = LiveEngine()
        StemsLookup.find = { StemsIndex.find($0) }
        StemsLookup.findPart = { StemsIndex.find($0, from: $1, to: $2) }
        if ProcessInfo.processInfo.arguments.contains("--engine-check") { EngineCheck.run(engine) }
        return engine
    }

    static func analyzer() -> SongAnalyzer? { EssentiaAnalyzer() }
    static func recorder() -> MicRecorder? { LiveMicRecorder() }
    /// The recording screen's engine. None yet: `LiveRecordingStudio` takes its place.
    static func studio() -> RecordingStudio? { nil }
}

/// `--engine-check` plays the first song of the Muskey folder two semitones up at 90% speed and writes what the engine
/// does to engine-check.json in the folder, twice a second: the time, whether it plays, the output's peak and the
/// core's counters. Then it renders the song with the same changes to engine-check.m4a, for checking the engine on a
/// simulator or a phone without looking at the screen.
@MainActor
enum EngineCheck {
    final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Float = 0
        func add(_ peak: Float) { lock.withLock { value = max(value, peak) } }
        func take() -> Float {
            lock.withLock {
                defer { value = 0 }
                return value
            }
        }
    }

    static func run(_ engine: LiveEngine) {
        Task { @MainActor in
            let report = Library.folder.appendingPathComponent("engine-check.json")
            var lines: [[String: Any]] = []
            func write() { try? JSONSerialization.data(withJSONObject: lines, options: [.prettyPrinted, .sortedKeys]).write(to: report) }
            // The library scans the folder after launch.
            var songs: [Song] = []
            for _ in 0 ..< 100 {
                try? await Task.sleep(for: .milliseconds(200))
                songs = AppModel.shared?.library.localSongs.filter { !($0.source.path ?? "").hasPrefix("engine-check") } ?? []
                if !songs.isEmpty { break }
            }
            guard let song = songs.sorted(by: { $0.title < $1.title }).first, let player = AppModel.shared?.player else {
                lines.append(["error": "no song in the Muskey folder"])
                return write()
            }
            let peak = Peak()
            engine.meterOutput { peak.add($0) }
            AppModel.shared?.face = .player
            await player.play(song, context: .single)
            player.setSemitones(2)
            player.setSpeed(0.9)
            let started = Date()
            for _ in 0 ..< 20 {
                try? await Task.sleep(for: .milliseconds(500))
                let state = engine.core.state
                lines.append([
                    "song": song.title, "seconds": Date().timeIntervalSince(started), "time": engine.currentTime,
                    "duration": engine.duration, "playing": engine.isPlaying, "outputPeak": peak.take(),
                    "renders": state.renders, "underruns": state.underruns, "waiting": state.waiting,
                    "key": AppModel.shared?.player.song?.key ?? "", "bpm": AppModel.shared?.player.song?.bpm ?? 0,
                ])
                write()
            }
            player.togglePlay()
            let out = Library.folder.appendingPathComponent("engine-check.m4a")
            let began = Date()
            do {
                try await engine.render(to: out) { _ in }
                let file = try AVAudioFile(forReading: out)
                lines.append(["render": out.lastPathComponent, "renderSeconds": Date().timeIntervalSince(began),
                              "renderedDuration": Double(file.length) / file.processingFormat.sampleRate, "songDuration": engine.duration])
            } catch {
                lines.append(["renderError": error.localizedDescription])
            }
            write()
        }
    }
}
