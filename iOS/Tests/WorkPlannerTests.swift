@testable import Muskey
import XCTest

/// Where the notes of an instrument are transcribed and where lyrics are timed: the iPhone or a paired Mac.
final class WorkPlannerTests: XCTestCase {
    /// A Mac on the same Wi-Fi, warm, with the song and its stems.
    private func mac(_ id: String = "studio", speed: Double = 12, stemsSpeed: Double = 3, busy: Bool = false, working: Bool = false,
                     hasStems: Bool = true, hasSong: Bool = true, upload: Double = 2_000_000) -> WorkPlanner.Mac {
        WorkPlanner.Mac(id: id, speed: speed, stemsSpeed: stemsSpeed, startup: StemsPlanner.macOverhead, busy: busy, working: working,
                        hasStems: hasStems, hasSong: hasSong, download: 4_000_000, upload: upload, latency: 0.25)
    }

    private func notes(duration: TimeInterval = 200, heard: TimeInterval? = nil) -> WorkPlanner.Job {
        WorkPlanner.Job(kind: .notes, duration: duration, heard: heard ?? duration, bytes: 8_000_000)
    }

    private func lyrics(duration: TimeInterval = 200) -> WorkPlanner.Job {
        WorkPlanner.Job(kind: .lyrics, duration: duration, heard: duration, bytes: 8_000_000)
    }

    // MARK: Notes

    func testNoMacTranscribesOnTheIPhone() {
        let plan = WorkPlanner.plan(notes(), phone: .init(speed: 4, stemsWait: 0), macs: [])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertEqual(plan.estimate(.iPhone)?.total ?? 0, 50, accuracy: 0.01)
    }

    func testIPhoneWithoutTheNotesModelUsesTheMac() {
        // Even a slow Mac that has to separate the song first beats an iPhone that can't transcribe.
        let plan = WorkPlanner.plan(notes(), phone: .init(speed: 0, stemsWait: 0), macs: [mac(speed: 2, hasStems: false)])
        XCTAssertEqual(plan.device, .mac("studio"))
    }

    func testFasterMacWithTheStemsTranscribes() {
        // 200 s of bass: 50 s on the iPhone, about 19 s on the Mac with the request and the model.
        let plan = WorkPlanner.plan(notes(), phone: .init(speed: 4, stemsWait: 0), macs: [mac()])
        XCTAssertEqual(plan.device, .mac("studio"))
        XCTAssertLessThan(plan.estimate(.mac("studio"))!.total, 20)
    }

    func testCloseCallStaysOnTheIPhone() {
        // The Mac's estimate leans on the network, so it has to win by more than 15%.
        let plan = WorkPlanner.plan(notes(), phone: .init(speed: 4, stemsWait: 0), macs: [mac(speed: 4.4)])
        XCTAssertEqual(plan.device, .iPhone)
    }

    func testShortLoopWithStemsOnTheIPhoneStaysThere() {
        // An 8 s loop with its context: 3 s on the iPhone, while the Mac would separate the whole song first.
        let plan = WorkPlanner.plan(notes(heard: 12), phone: .init(speed: 4, stemsWait: 0), macs: [mac(hasStems: false)])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertGreaterThan(plan.estimate(.mac("studio"))!.separation, 60)
    }

    func testIPhoneThatWaitsForItsStemsLosesToAMacWithThem() {
        let plan = WorkPlanner.plan(notes(), phone: .init(speed: 4, stemsWait: 90), macs: [mac()])
        XCTAssertEqual(plan.device, .mac("studio"))
        XCTAssertEqual(plan.estimate(.iPhone)?.separation ?? 0, 90, accuracy: 0.01)
    }

    func testUploadOverASlowLinkCounts() {
        // 8 MB at 50 kB/s is 160 s before the Mac starts.
        let plan = WorkPlanner.plan(notes(), phone: .init(speed: 4, stemsWait: 0), macs: [mac(hasStems: false, hasSong: false, upload: 50000)])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertEqual(plan.estimate(.mac("studio"))?.upload ?? 0, 160.25, accuracy: 0.01)
    }

    func testBusyOrWorkingMacsAreLeftOut() {
        // A Mac that separates another song can still transcribe from stems that it has.
        let busy = WorkPlanner.plan(notes(), phone: .init(speed: 4, stemsWait: 0), macs: [mac(busy: true, hasStems: false)])
        XCTAssertEqual(busy.device, .iPhone)
        XCTAssertEqual(busy.estimates.count, 1)
        let busyWithStems = WorkPlanner.plan(notes(), phone: .init(speed: 4, stemsWait: 0), macs: [mac(busy: true)])
        XCTAssertEqual(busyWithStems.device, .mac("studio"))
        let working = WorkPlanner.plan(notes(), phone: .init(speed: 4, stemsWait: 0), macs: [mac(working: true)])
        XCTAssertEqual(working.device, .iPhone)
    }

    func testFasterOfTwoMacs() {
        let plan = WorkPlanner.plan(notes(), phone: .init(speed: 4, stemsWait: 0), macs: [mac("laptop", speed: 8), mac("studio", speed: 20)])
        XCTAssertEqual(plan.device, .mac("studio"))
    }

    // MARK: Lyrics

    func testMacFitBeatsTheSpeechTranscriberEvenWhenSlower() {
        // The iPhone would hear the words in 50 s; the Mac separates and fits on the vocals in about 80 s.
        let phone = WorkPlanner.Phone(speed: 4, stemsWait: 0, method: .heard)
        let plan = WorkPlanner.plan(lyrics(), phone: phone, macs: [mac(speed: 20, hasStems: false)])
        XCTAssertEqual(plan.device, .mac("studio"))
        XCTAssertGreaterThan(plan.estimate(.mac("studio"))!.total, plan.estimate(.iPhone)!.total)
    }

    func testMacFitOnTheVocalsBeatsTheIPhoneFitOnTheSong() {
        let phone = WorkPlanner.Phone(speed: 20, stemsWait: 0, method: .fitSong)
        let plan = WorkPlanner.plan(lyrics(), phone: phone, macs: [mac(speed: 20, hasStems: false)])
        XCTAssertEqual(plan.device, .mac("studio"))
    }

    func testIPhoneFitOnItsVocalsWinsACloseCall() {
        let phone = WorkPlanner.Phone(speed: 20, stemsWait: 0, method: .fitVocals)
        let plan = WorkPlanner.plan(lyrics(), phone: phone, macs: [mac(speed: 20)])
        XCTAssertEqual(plan.device, .iPhone)
    }

    func testIPhoneThatTriedEverythingLeavesTheLyricsToTheMac() {
        let phone = WorkPlanner.Phone(speed: 0, stemsWait: .infinity, method: .heard)
        XCTAssertEqual(WorkPlanner.plan(lyrics(), phone: phone, macs: [mac()]).device, .mac("studio"))
        XCTAssertEqual(WorkPlanner.plan(lyrics(), phone: phone, macs: []).device, .iPhone)
    }

    // MARK: No file on the iPhone

    /// A song of a Mac's folders that plays on the Mac, or streams ahead of its copy.
    private func withoutFile(_ job: WorkPlanner.Job) -> WorkPlanner.Job {
        var job = job
        job.phoneHasFile = false
        return job
    }

    func testNotesWithoutAFileGoToAMacThatHasTheSong() {
        // Even an iPhone that would transcribe in 20 s can't hear a song that it doesn't have.
        let plan = WorkPlanner.plan(withoutFile(notes()), phone: .init(speed: 10, stemsWait: 0), macs: [mac(speed: 2, hasStems: false)])
        XCTAssertEqual(plan.device, .mac("studio"))
        XCTAssertEqual(plan.estimate(.iPhone)?.total, .infinity)
    }

    func testMacWithTheSongCountsNoUpload() {
        // A slow link doesn't matter: the Mac has the song by its id, and only the notes come back.
        let plan = WorkPlanner.plan(withoutFile(notes()), phone: .init(speed: 4, stemsWait: 0),
                                    macs: [mac(hasStems: false, hasSong: true, upload: 1000)])
        XCTAssertEqual(plan.device, .mac("studio"))
        XCTAssertEqual(plan.estimate(.mac("studio"))?.upload, 0)
        XCTAssertGreaterThan(plan.estimate(.mac("studio"))!.separation, 60)
    }

    func testMacWithoutTheSongCantWorkWithoutAFile() {
        // Nothing can be sent to it, so no device can do the job.
        let other = mac("laptop", hasStems: false, hasSong: false)
        let notesPlan = WorkPlanner.plan(withoutFile(notes()), phone: .init(speed: 4, stemsWait: 0), macs: [other])
        XCTAssertEqual(notesPlan.device, .iPhone)
        XCTAssertEqual(notesPlan.estimates.count, 1)
        XCTAssertEqual(notesPlan.estimate(.iPhone)?.total, .infinity)
        let lyricsPlan = WorkPlanner.plan(withoutFile(lyrics()), phone: .init(speed: 0, stemsWait: .infinity, method: .heard), macs: [other, mac()])
        XCTAssertEqual(lyricsPlan.device, .mac("studio"))
        XCTAssertNil(lyricsPlan.estimate(.mac("laptop")))
    }

    func testLyricsWithoutAFileGoToTheMac() {
        // An iPhone with the vocals and a fast fit would win with a file.
        let phone = WorkPlanner.Phone(speed: 40, stemsWait: 0, method: .fitVocals)
        XCTAssertEqual(WorkPlanner.plan(lyrics(), phone: phone, macs: [mac(speed: 20)]).device, .iPhone)
        XCTAssertEqual(WorkPlanner.plan(withoutFile(lyrics()), phone: phone, macs: [mac(speed: 20)]).device, .mac("studio"))
    }

    func testBusyMacWithoutStemsLeavesNoDeviceWithoutAFile() {
        let plan = WorkPlanner.plan(withoutFile(notes()), phone: .init(speed: 4, stemsWait: 0), macs: [mac(busy: true, hasStems: false)])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertFalse(plan.estimate(.iPhone)!.total.isFinite)
    }

    @MainActor func testMacProgressWaitsForTheSeparation() {
        // The Mac's job names the transcription first, then separates, then transcribes.
        var shown: [Double] = []
        let estimate = WorkPlanner.Estimate(device: .mac("studio"), total: 100, method: .fitVocals, upload: 0, separation: 60, work: 39.7, download: 0.3)
        let report = AppModel.weighted(estimate) { shown.append($0) }
        report(.work, 0)
        report(.separation, 0.5)
        report(.work, 0)
        report(.work, 0.5)
        XCTAssertEqual(shown.count, 4)
        XCTAssertEqual(shown[0], 0, accuracy: 0.001)
        XCTAssertEqual(shown[1], 0.3, accuracy: 0.001)
        XCTAssertEqual(shown[2], 0.6, accuracy: 0.001)
        XCTAssertEqual(shown[3], 0.7985, accuracy: 0.001)
    }

    @MainActor func testLyricsOnTheIPhoneByWhatItHasAndTried() {
        let speeds = PhoneWorkSpeed(notes: [], fit: [10], heard: [3])
        XCTAssertEqual(AppModel.lyricsPhone(stems: true, tried: [], aligner: true, speeds: speeds), .init(speed: 10, stemsWait: 0, method: .fitVocals))
        XCTAssertEqual(AppModel.lyricsPhone(stems: false, tried: [], aligner: true, speeds: speeds), .init(speed: 10, stemsWait: 0, method: .fitSong))
        XCTAssertEqual(AppModel.lyricsPhone(stems: false, tried: [], aligner: false, speeds: speeds), .init(speed: 3, stemsWait: 0, method: .heard))
        XCTAssertEqual(AppModel.lyricsPhone(stems: false, tried: ["fit-song"], aligner: true, speeds: speeds).method, .heard)
        XCTAssertEqual(AppModel.lyricsPhone(stems: false, tried: ["fit-song", "heard-song"], aligner: true, speeds: speeds).speed, 0)
    }

    // MARK: Learning

    func testPhoneWorkSpeedLearns() {
        var speeds = PhoneWorkSpeed()
        XCTAssertEqual(speeds.notesSpeed, WorkPlanner.defaultPhoneNotesSpeed)
        speeds.add(.notes, audio: 200, seconds: 40)
        speeds.add(.notes, audio: 200, seconds: 20)
        // A short loop is mostly the model starting, so it isn't kept.
        speeds.add(.notes, audio: 3, seconds: 2)
        XCTAssertEqual(speeds.notes, [5, 10])
        XCTAssertEqual(speeds.notesSpeed, 5)
        speeds.add(.fit, audio: 180, seconds: 9)
        XCTAssertEqual(speeds.fitSpeed, 20)
        XCTAssertEqual(speeds.heardSpeed, WorkPlanner.defaultPhoneHeardSpeed)

        let defaults = UserDefaults(suiteName: "work-planner-tests-\(UUID().uuidString)")!
        speeds.save(defaults)
        XCTAssertEqual(PhoneWorkSpeed.load(defaults), speeds)
    }

    // MARK: Lyrics written by ear

    private func write(duration: TimeInterval = 200) -> WorkPlanner.Job {
        WorkPlanner.Job(kind: .write, duration: duration, heard: duration, bytes: 8_000_000)
    }

    func testMacWhisperWritesEvenWhenTheIPhoneIsSooner() {
        // The iPhone's speech transcriber on the whole song: 50 s. A Mac that separates first and then runs Whisper takes
        // over a minute, and still writes them, since Whisper tells the language by itself.
        let phone = WorkPlanner.Phone(speed: 4, stemsWait: 0, method: .heard)
        let plan = WorkPlanner.plan(write(), phone: phone, macs: [mac(speed: 6, hasStems: false)])
        XCTAssertEqual(plan.device, .mac("studio"))
        XCTAssertEqual(plan.estimate(.mac("studio"))?.method, .whisper)
        XCTAssertGreaterThan(plan.estimate(.mac("studio"))!.total, plan.estimate(.iPhone)!.total)
    }

    func testIPhoneWritesWhenNoMacCan() {
        let phone = WorkPlanner.Phone(speed: 4, stemsWait: 0, method: .heard)
        XCTAssertEqual(WorkPlanner.plan(write(), phone: phone, macs: []).device, .iPhone)
        XCTAssertEqual(WorkPlanner.plan(write(), phone: phone, macs: [mac(working: true)]).device, .iPhone)
        XCTAssertEqual(WorkPlanner.plan(write(), phone: phone, macs: [mac(busy: true, hasStems: false)]).device, .iPhone)
        XCTAssertEqual(WorkPlanner.plan(write(), phone: phone, macs: []).estimate(.iPhone)?.total ?? 0, 50, accuracy: 0.01)
    }

    func testSoonerOfTwoMacsWrites() {
        let phone = WorkPlanner.Phone(speed: 0, stemsWait: .infinity, method: .heard)
        let plan = WorkPlanner.plan(write(), phone: phone, macs: [mac("laptop", speed: 6, hasStems: false), mac(speed: 6)])
        XCTAssertEqual(plan.device, .mac("studio"))
    }

    func testWritingWithoutAFileGoesToAMacThatHasTheSong() {
        let phone = WorkPlanner.Phone(speed: 4, stemsWait: 0, method: .heard)
        let plan = WorkPlanner.plan(withoutFile(write()), phone: phone, macs: [mac("laptop", hasStems: false, hasSong: false), mac()])
        XCTAssertEqual(plan.device, .mac("studio"))
        XCTAssertNil(plan.estimate(.mac("laptop")))
        XCTAssertFalse(WorkPlanner.plan(withoutFile(write()), phone: phone, macs: []).estimate(.iPhone)!.total.isFinite)
    }

    // MARK: Lyrics timed by a Mac

    func testLyricsTimedByTheMacFitAreKept() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "work-planner-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let service = LiveLyricsService(cache: LyricsCache(url: folder.appending(path: "lyrics.json")))
        let song = Song(id: "local:Ada Vale/Low Tide/1 Paper Lanterns.m4a", source: .local(path: "Ada Vale/Low Tide/1 Paper Lanterns.m4a"),
                        title: "Paper Lanterns", artist: "Ada Vale", album: "Low Tide", trackNumber: 1, discNumber: 1, duration: 200, size: 0)
        let texts = ["Paper lanterns on the water", "Carry every name we gave", "Down the river to the harbour",
                     "Where the night is calm and grey", "Paper lanterns", "Carry them away"]
        let lines = texts.enumerated().map { Lyrics.Line(time: Double($0.offset) * 30, text: $0.element) }
        let key = LyricsCache.key(LiveLyricsService.query(song))
        service.cache[key] = LyricsCache.Entry(Lyrics(lines: lines, timing: .estimated))
        XCTAssertEqual(service.untimed(for: song), UntimedLyrics(lines: texts, tried: []))

        // Too few lines found: nothing is timed, and the fit on the vocals isn't tried again.
        let few = FittedLyrics(lines: [0], starts: [12], sung: 6, usable: false)
        XCTAssertNil(service.timed(for: song, fitted: few))
        XCTAssertEqual(service.untimed(for: song)?.tried, ["fit-vocals"])

        let found = FittedLyrics(lines: [0, 1, 2, 3, 4, 5], starts: [12, 31, 55, 70, 102, 118], sung: 6, usable: true)
        guard case let .ready(timed, _, estimated) = service.timed(for: song, fitted: found) else { return XCTFail("not timed") }
        XCTAssertFalse(estimated)
        XCTAssertEqual(timed.first?.time ?? 0, 12, accuracy: 0.5)
        XCTAssertEqual(service.cache[key]?.timedBy, "fit-vocals")
        XCTAssertNil(service.untimed(for: song))
    }
}
