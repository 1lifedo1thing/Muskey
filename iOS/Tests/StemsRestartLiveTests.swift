import AVFoundation
@testable import Muskey
import XCTest

/// An instrument changed for the first time on the real engine and the real player, with a stand-in for the models
/// that takes a set time for each window: the song fades out, starts again from the moment of the change, and from
/// then on plays the instruments that were chosen. The stand-in puts the whole song in the Vocals stem, so Guitar alone
/// is silence and the full song is a loud sine.
@MainActor
final class StemsRestartLiveTests: XCTestCase {
    private let rate = engineRate
    private var files: [URL] = []

    override func tearDown() async throws {
        StemsController.fakeSeparation = nil
        for url in files { try? FileManager.default.removeItem(at: url) }
    }

    struct Sample: CustomStringConvertible {
        var at: Double, time: Double, level: Float, startingOver: Bool, arrived: Double?, heard: Bool, state: String
        var description: String {
            String(format: "%5.1f s  song %5.1f  level %.2f", at, time, level) + (startingOver ? "  restarting" : "") +
                (arrived.map { String(format: "  arrived %.1f", $0) } ?? "") + (heard ? "  stems heard" : "") + "  \(state)"
        }
    }

    /// Plays a sine of `seconds` from `start`, makes `change` after two seconds, and samples the output for `watch` seconds.
    private func run(windowSeconds: Double, seconds: Double = 120, start: TimeInterval = 20, watch: Double,
                     change: (Player) -> Void) async throws -> (samples: [Sample], player: Player) {
        StemsController.fakeSeparation = (windowSeconds, { window in
            let silence = [[Float]](repeating: [Float](repeating: 0, count: window[0].count), count: 2)
            var stems = [[[Float]]](repeating: silence, count: Stem.allCases.count)
            stems[Stem.vocals.rawValue] = window
            return stems
        })
        let id = UUID().uuidString
        let folder = Library.folder.appendingPathComponent("restart-tests")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(id).wav")
        try writeSine(seconds: seconds, to: url)
        files.append(url)
        let song = Song(id: "local:restart-tests/\(id).wav", source: .local(path: "restart-tests/\(id).wav"), title: "Restart \(id.prefix(4))",
                        artist: "Tests", album: "Restart", trackNumber: 1, discNumber: 1, duration: seconds, size: 0, key: nil, bpm: nil)

        let engine = LiveEngine(output: .manual)
        engine.stemsKey = { "restart-test-\(id)" }
        engine.modelLocation = { _ in nil }
        let defaults = UserDefaults(suiteName: "restart-tests")!
        defaults.removePersistentDomain(forName: "restart-tests")
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("restart-memory-\(id).json")
        let model = AppModel(engine: engine, mac: MockMac(), lyrics: MockLyrics(), analyzer: nil, models: MockModels(),
                             recorder: MockRecorder(), notes: MockNotes(), settings: AppSettings(defaults: defaults),
                             memory: SongMemoryStore(url: memory))
        let pump = RenderPump(core: engine.core)
        pump.start()
        defer {
            pump.stop()
            if let stems = engine.stems {
                stems.stop()
                files += [stems.file.url, stems.file.url.appendingPathExtension("partial")]
            }
        }
        let player = model.player
        await player.play(song, context: .album(id: song.albumID))
        await engine.song?.waitUntilFinished()
        player.seek(to: start)
        if !player.isPlaying { player.togglePlay() }
        try await Task.sleep(for: .seconds(2))
        change(player)
        let began = Date()
        var samples: [Sample] = []
        while Date().timeIntervalSince(began) < watch {
            try await Task.sleep(for: .milliseconds(100))
            let state = switch player.stemsState {
            case .none: "none"
            case let .separating(progress): String(format: "separating %.0f%%", progress * 100)
            case .ready: "ready"
            case .failed: "failed"
            }
            samples.append(Sample(at: Date().timeIntervalSince(began), time: player.time, level: pump.rms(last: Int(rate * 0.1)),
                                  startingOver: player.startingOver, arrived: engine.stemsArrivedAt, heard: engine.stemsHeard, state: state))
        }
        return (samples, player)
    }

    /// The samples after the restart: from the first one that plays again after the fade and the silent second.
    private func afterRestart(_ samples: [Sample]) -> ArraySlice<Sample>? {
        guard let first = samples.firstIndex(where: \.startingOver),
              let end = samples[first...].firstIndex(where: { !$0.startingOver }) else { return nil }
        return samples[end...]
    }

    private func check(windowSeconds: Double, change: (Player) -> Void, name: String) async throws {
        let (samples, _) = try await run(windowSeconds: windowSeconds, watch: windowSeconds + 14, change: change)
        print("\(name), \(windowSeconds) s a window:\n" + samples.map { "  \($0)" }.joined(separator: "\n"))
        let after = try XCTUnwrap(afterRestart(samples), "the song never started again")
        // The first 5 seconds after the restart play the instruments that were chosen: silence here.
        let loud = after.prefix(50).filter { $0.level > 0.05 }
        XCTAssertTrue(loud.isEmpty, "\(name): the full song played after the restart at \(loud.map { String(format: "%.1f", $0.at) })")
    }

    func testGuitarAloneAfterTheRestartFastWindows() async throws {
        try await check(windowSeconds: 1.5, change: { $0.solo(.guitar) }, name: "Guitar alone")
    }

    /// A separation slower than the song, as on an iPhone that separates less than a second of song in each second:
    /// the song plays on as it was until the stems last to its end, then starts again and plays Guitar alone to its end.
    func testSlowSeparationWaitsUntilTheStemsLastToTheEnd() async throws {
        let (samples, _) = try await run(windowSeconds: 5, seconds: 40, start: 10, watch: 50) { $0.solo(.guitar) }
        print("Guitar alone, slow separation:\n" + samples.map { "  \($0)" }.joined(separator: "\n"))
        let first = try XCTUnwrap(samples.firstIndex(where: \.startingOver), "the song never started again")
        // Before the restart, the song plays as it was: the stems that are there don't cross in for a moment.
        XCTAssertTrue(samples[..<first].filter { $0.at > 0.5 }.allSatisfy { $0.level > 0.2 })
        let after = try XCTUnwrap(afterRestart(samples))
        let playing = after.filter { $0.time < 39 && $0.time > 0.5 }
        XCTAssertGreaterThan(playing.count, 20)
        let loud = playing.filter { $0.level > 0.05 }
        XCTAssertTrue(loud.isEmpty, "the full song played after the restart at \(loud.map { String(format: "%.1f", $0.time) })")
    }

    func testVocalsMutedAfterTheRestart() async throws {
        try await check(windowSeconds: 2.5, change: { $0.setVolume(0, of: .vocals) }, name: "Vocals off")
    }

    private func writeSine(seconds: Double, to url: URL) throws {
        let count = Int(rate * seconds), fade = Int(rate * 0.005)
        let samples = (0 ..< count).map { i -> Float in
            let gain = Float(min(1, Double(min(i, count - 1 - i)) / Double(fade)))
            return 0.5 * gain * sin(2 * .pi * 440 * Float(i) / Float(rate))
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        samples.withUnsafeBufferPointer {
            buffer.floatChannelData![0].update(from: $0.baseAddress!, count: count)
            buffer.floatChannelData![1].update(from: $0.baseAddress!, count: count)
        }
        try file.write(from: buffer)
    }
}
