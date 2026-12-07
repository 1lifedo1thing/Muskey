@testable import Muskey
import XCTest

@MainActor
final class MyVoiceTests: XCTestCase {
    private typealias Range = MyVoice.Range
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "voice-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Math

    func testSamplesNeedAShiftAndAMelody() {
        let memories: [String: SongMemory] = [
            "a": SongMemory(semitones: -2),
            "b": SongMemory(semitones: 3),
            // Only the tempo changed: nothing about the voice.
            "c": SongMemory(semitones: 0, speed: 0.9),
            // No melody range known.
            "d": SongMemory(semitones: 1),
        ]
        let melodies = ["a": Range(low: 50, high: 62), "b": Range(low: 40, high: 55), "c": Range(low: 45, high: 60)]
        XCTAssertEqual(MyVoice.samples(memories: memories, melodies: melodies), [Range(low: 48, high: 60), Range(low: 43, high: 58)])
    }

    func testRangeIsTheMiddleOfAtLeastThreeSamples() {
        XCTAssertNil(MyVoice.range(of: []))
        XCTAssertNil(MyVoice.range(of: [Range(low: 45, high: 60), Range(low: 47, high: 62)]))
        let three = [Range(low: 45, high: 60), Range(low: 50, high: 70), Range(low: 47, high: 62)]
        XCTAssertEqual(MyVoice.range(of: three), Range(low: 47, high: 62))
        // An even count takes the mean of the two in the middle, so one odd song doesn't swing the range.
        XCTAssertEqual(MyVoice.range(of: three + [Range(low: 30, high: 90)]), Range(low: 46, high: 66))
    }

    func testSuggestionIsTheSmallestShiftThatFits() {
        let voice = Range(low: 45, high: 64)
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 48, high: 60), in: voice), 0)
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 52, high: 67), in: voice), -3)
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 41, high: 55), in: voice), 4)
        // Exactly as wide as the voice: one shift fits.
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 47, high: 66), in: voice), -2)
        // Wider than the voice.
        XCTAssertNil(MyVoice.suggestion(for: Range(low: 44, high: 66), in: voice))
        // Would need more than the ring's shifts: +7 and −7.
        XCTAssertNil(MyVoice.suggestion(for: Range(low: 38, high: 50), in: voice))
        XCTAssertNil(MyVoice.suggestion(for: Range(low: 60, high: 71), in: voice))
        // The ends of the ring.
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 58, high: 70), in: voice), -6)
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 40, high: 50), in: voice), 5)
        // Notes compare as the nearest semitone, the way they show.
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 44.6, high: 64.4), in: voice), 0)
    }

    func testNoteNames() {
        XCTAssertEqual(MyVoice.noteName(45), "A2")
        XCTAssertEqual(MyVoice.noteName(64), "E4")
        XCTAssertEqual(MyVoice.noteName(60), "C4")
        XCTAssertEqual(MyVoice.noteName(61.4), "C#4")
        XCTAssertEqual(MyVoice.noteName(21), "A0")
        XCTAssertEqual(MyVoice.noteName(11), "B-1")
    }

    // MARK: In the app

    private func song(_ name: String, melody: ClosedRange<Double>?) -> Song {
        Song(id: "local:\(name).m4a", source: .local(path: "\(name).m4a"), title: name, artist: "Ada Vale", album: "Low Tide", trackNumber: 1,
             discNumber: 1, duration: 180, size: 0, melodyLow: melody?.lowerBound, melodyHigh: melody?.upperBound)
    }

    func testLearnsFromSavedShiftsAndSuggests() async throws {
        let memory = SongMemoryStore(url: folder.appending(path: "memory.json"))
        let voice = MyVoice(url: folder.appending(path: "melodies.json"))
        let defaults = UserDefaults(suiteName: "voice-tests")!
        let model = AppModel(engine: MockEngine(), mac: nil, lyrics: nil, analyzer: nil, settings: AppSettings(defaults: defaults), memory: memory,
                             voice: voice)
        let a = song("a", melody: 50 ... 62), b = song("b", melody: 52 ... 66), c = song("c", melody: 45 ... 58)
        let d = song("d", melody: 52 ... 63), e = song("e", melody: nil)
        model.library.localSongs = [a, b, c, d, e]
        XCTAssertEqual(voice.rangeText, "0 of 3 songs")

        memory.save(SongMemory(semitones: -2), for: a)
        memory.save(SongMemory(semitones: -5), for: b)
        voice.refresh()
        XCTAssertEqual(voice.rangeText, "2 of 3 songs")
        XCTAssertNil(voice.range)

        memory.save(SongMemory(semitones: 2), for: c)
        voice.refresh()
        // Samples 48–60, 47–61 and 47–60.
        XCTAssertEqual(voice.range, Range(low: 47, high: 60))
        XCTAssertEqual(voice.rangeText, "B2 to C4")

        await model.player.play(d, context: .single)
        XCTAssertEqual(model.suggestedShift, -3)
        // The suggestion never changes the key.
        XCTAssertEqual(model.player.semitones, 0)

        // An iPhone song without a melody range: no suggestion until its vocals are separated.
        memory.save(SongMemory(semitones: 1), for: e)
        await model.player.play(e, context: .single)
        XCTAssertNil(model.suggestedShift)
        model.player.toggleVocals()
        for _ in 0 ..< 50 where voice.sampleCount < 4 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(voice.sampleCount, 4)
        // The mock's vocals sing 52–69, wider than the range.
        XCTAssertEqual(voice.melodies[e.memoryKey], Range(low: 52, high: 69))
        XCTAssertNil(model.suggestedShift)

        // The melody range of the iPhone song is kept for the next launch.
        let relaunched = MyVoice(url: folder.appending(path: "melodies.json"))
        XCTAssertEqual(relaunched.melodies[e.memoryKey], Range(low: 52, high: 69))
    }
}
