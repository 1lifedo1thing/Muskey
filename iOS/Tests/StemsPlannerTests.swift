@testable import Muskey
import XCTest

final class StemsPlannerTests: XCTestCase {
    /// A four-minute song of 8 MB, heard from its start.
    private let song = StemsPlanner.Job(duration: 240, position: 0, speed: 1, bytes: 8_000_000)
    private let phone = StemsPlanner.Phone(speed: 1.5, firstStems: 6, hasStems: false)

    private func mac(_ id: String = "m", speed: Double = 5, busy: Bool = false, hasStems: Bool = false, hasSong: Bool = true,
                     download: Double = 4_000_000, upload: Double = 4_000_000, latency: TimeInterval = 0.25) -> StemsPlanner.Mac {
        StemsPlanner.Mac(id: id, speed: speed, busy: busy, hasStems: hasStems, hasSong: hasSong, download: download, upload: upload, latency: latency)
    }

    func testNoMacSeparatesOnTheIPhone() {
        let plan = StemsPlanner.plan(song, phone: phone, macs: [])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertNil(plan.backup)
        XCTAssertEqual(plan.estimate(.iPhone)?.firstStems, 6)
        XCTAssertEqual(plan.estimate(.iPhone)?.missing, 6)
    }

    func testStemsOnTheIPhoneWin() {
        let plan = StemsPlanner.plan(song, phone: StemsPlanner.Phone(speed: 1.5, firstStems: 6, hasStems: true),
                                     macs: [mac(hasStems: true, download: 1_000_000_000)])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertEqual(plan.estimate(.iPhone)?.missing, 0)
    }

    /// A Mac five times faster still loses to an iPhone that keeps up: its stems arrive whole, after the separation
    /// of the whole song and a download of about 300 MB.
    func testIPhoneThatKeepsUpBeatsAFasterMac() throws {
        let plan = StemsPlanner.plan(song, phone: phone, macs: [mac()])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertNil(plan.backup)
        let estimate = try XCTUnwrap(plan.estimate(.mac("m")))
        XCTAssertEqual(estimate.separation, 1.5 + 48 + 0.5, accuracy: 0.01)
        XCTAssertEqual(estimate.download, 0.25 + 240 * StemsPlanner.stemsBytesPerSecond / 4_000_000, accuracy: 0.01)
        XCTAssertEqual(estimate.upload, 0)
        XCTAssertEqual(estimate.firstStems, 0.25 + estimate.separation + estimate.download, accuracy: 0.01)
    }

    func testStemsSizeIsAbout1point2MBASecond() {
        XCTAssertEqual(StemsPlanner.stemsBytesPerSecond, Double(Stem.allCases.count) * 4 * 44100)
        XCTAssertGreaterThan(StemsPlanner.stemsBytesPerSecond, 1_000_000)
    }

    /// In the background without the memory for the CPU, the iPhone can't separate at all, so a Mac does, even when
    /// the song has to be sent to it first.
    func testIPhoneThatCantSeparateUsesTheMac() throws {
        let stuck = StemsPlanner.Phone(speed: 0, firstStems: .infinity, hasStems: false)
        let plan = StemsPlanner.plan(song, phone: stuck, macs: [mac(hasSong: false, download: 1_000_000, upload: 500_000, latency: 0.5)])
        XCTAssertEqual(plan.device, .mac("m"))
        let estimate = try XCTUnwrap(plan.estimate(.mac("m")))
        XCTAssertEqual(estimate.upload, 0.5 + 16, accuracy: 0.01)
        XCTAssertEqual(plan.estimate(.iPhone)?.missing, 240)
    }

    /// An iPhone that separates slower than the song plays the stems only once they last to the end of the song, so a
    /// Mac that separates the whole song and sends it over the network wins, and the iPhone doesn't separate at all.
    func testSlowIPhoneLosesToAMac() throws {
        let slow = StemsPlanner.Phone(speed: 0.43, firstStems: 15, hasStems: false)
        let plan = StemsPlanner.plan(song, phone: slow, macs: [mac(speed: 3.2, download: 3_900_000)])
        XCTAssertEqual(plan.device, .mac("m"))
        XCTAssertNil(plan.backup)
        // 240 s of song with the iPhone at 43% of the song's speed: 57% of it, and 3 s, separated before the restart.
        XCTAssertEqual(try XCTUnwrap(plan.estimate(.iPhone)).firstStems, 15 + (240 * 0.57 + 3) / 0.43, accuracy: 0.01)
    }

    /// Late in the song, the slow iPhone has little left to separate and wins, and a Mac whose stems can still arrive
    /// while the song plays separates the whole song next to it.
    func testSlowIPhoneGetsAMacBackup() throws {
        let slow = StemsPlanner.Phone(speed: 0.5, firstStems: 8, hasStems: false)
        let late = StemsPlanner.Job(duration: 240, position: 110, speed: 1, bytes: 8_000_000)
        let plan = StemsPlanner.plan(late, phone: slow, macs: [mac(download: 4_000_000)])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertEqual(plan.backup, "m")
        let estimate = try XCTUnwrap(plan.estimate(.iPhone))
        XCTAssertEqual(estimate.firstStems, 8 + (130 * 0.5 + 3) / 0.5, accuracy: 0.01)
        // The 130 seconds left of the song end before the restart, so all of them play without the stems.
        XCTAssertEqual(estimate.missing, 130, accuracy: 0.01)
    }

    func testNoBackupWhenTheMacArrivesAfterTheSong() {
        let slow = StemsPlanner.Phone(speed: 0.5, firstStems: 8, hasStems: false)
        let nearEnd = StemsPlanner.Job(duration: 240, position: 225, speed: 1, bytes: 8_000_000)
        let plan = StemsPlanner.plan(nearEnd, phone: slow, macs: [mac(download: 40_000_000)])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertNil(plan.backup)
    }

    /// Stems that the Mac has already, on a fast network, arrive before the iPhone's first window.
    func testCachedStemsOnAFastNetworkWin() throws {
        let slowStart = StemsPlanner.Phone(speed: 1.5, firstStems: 20, hasStems: false)
        let plan = StemsPlanner.plan(song, phone: slowStart, macs: [mac(hasStems: true, download: 100_000_000)])
        XCTAssertEqual(plan.device, .mac("m"))
        XCTAssertEqual(try XCTUnwrap(plan.estimate(.mac("m"))).separation, 0)
    }

    /// The Mac has to win by more than the margin, since its estimate leans on the network.
    func testCloseCallStaysOnTheIPhone() {
        // The cached stems arrive in about 6.4 s, against 7 s for the iPhone's first window.
        let plan = StemsPlanner.plan(song, phone: StemsPlanner.Phone(speed: 1.5, firstStems: 7, hasStems: false),
                                     macs: [mac(hasStems: true, download: 50_000_000)])
        XCTAssertEqual(plan.device, .iPhone)
    }

    func testBusyMacIsLeftOut() {
        let stuck = StemsPlanner.Phone(speed: 0, firstStems: .infinity, hasStems: false)
        let plan = StemsPlanner.plan(song, phone: stuck, macs: [mac(busy: true)])
        XCTAssertEqual(plan.device, .iPhone)
        XCTAssertNil(plan.estimate(.mac("m")))
        // A busy Mac still sends stems that it has.
        XCTAssertEqual(StemsPlanner.plan(song, phone: stuck, macs: [mac(busy: true, hasStems: true)]).device, .mac("m"))
    }

    func testUploadCountsForASongTheMacDoesntHave() throws {
        let has = try XCTUnwrap(StemsPlanner.plan(song, phone: phone, macs: [mac()]).estimate(.mac("m")))
        let sends = try XCTUnwrap(StemsPlanner.plan(song, phone: phone, macs: [mac(hasSong: false, upload: 1_000_000)]).estimate(.mac("m")))
        XCTAssertEqual(sends.firstStems - has.firstStems, 0.25 + 8, accuracy: 0.01)
    }

    func testFasterMacOfTwoWins() {
        let stuck = StemsPlanner.Phone(speed: 0, firstStems: .infinity, hasStems: false)
        let plan = StemsPlanner.plan(song, phone: stuck, macs: [mac("slow", speed: 3), mac("fast", speed: 12)])
        XCTAssertEqual(plan.device, .mac("fast"))
        // On a slow network, the slower Mac that has the stems wins over the faster one that has to separate.
        let remote = StemsPlanner.plan(song, phone: stuck, macs: [mac("cached", speed: 3, hasStems: true, download: 1_000_000),
                                                                  mac("fast", speed: 12, download: 1_000_000)])
        XCTAssertEqual(remote.device, .mac("cached"))
    }

    /// A Mac that has to load its models first loses to one that has them loaded.
    func testColdMacCountsTheModelLoad() throws {
        let stuck = StemsPlanner.Phone(speed: 0, firstStems: .infinity, hasStems: false)
        var cold = mac("cold", speed: 3.2)
        cold.startup = 26.5
        let warm = mac("warm", speed: 3)
        let plan = StemsPlanner.plan(song, phone: stuck, macs: [cold, warm])
        XCTAssertEqual(plan.device, .mac("warm"))
        XCTAssertEqual(try XCTUnwrap(plan.estimate(.mac("cold"))).separation, 26.5 + 75 + 0.5, accuracy: 0.01)
    }

    func testFasterPlaybackFallsBehind() throws {
        let fast = StemsPlanner.Job(duration: 240, position: 0, speed: 1.5, bytes: 8_000_000)
        let iPhone = StemsPlanner.Phone(speed: 1.2, firstStems: 6, hasStems: false)
        let plan = StemsPlanner.plan(fast, phone: iPhone, macs: [mac(download: 40_000_000)])
        XCTAssertEqual(plan.backup, "m")
        XCTAssertEqual(try XCTUnwrap(plan.estimate(.iPhone)).missing, 6 + (240 * 0.2 + 3) / 1.2, accuracy: 0.01)
    }

    func testPhoneSpeedLearnsAndFallsBack() {
        var speeds = PhoneStemsSpeed()
        XCTAssertEqual(speeds.gpuSpeed, StemsPlanner.defaultPhoneSpeed)
        XCTAssertEqual(speeds.firstStemsDelay, StemsPlanner.defaultFirstStems)
        speeds.add(speed: 2, onCPU: false, firstStems: 4)
        speeds.add(speed: 3, onCPU: false, firstStems: 5)
        speeds.add(speed: 2.5, onCPU: false, firstStems: nil)
        speeds.add(speed: 0.4, onCPU: true, firstStems: 30)
        XCTAssertEqual(speeds.gpuSpeed, 2.5)
        XCTAssertEqual(speeds.cpuSpeed, 0.4)
        // A run on the CPU doesn't count for the delay in front.
        XCTAssertEqual(speeds.firstStems, [4, 5])
        for i in 0 ..< 10 { speeds.add(speed: Double(i + 1), onCPU: false, firstStems: nil) }
        XCTAssertEqual(speeds.gpu.count, 8)

        let front = speeds.phone(inBackground: false, cpuFits: false, hasStems: false)
        XCTAssertEqual(front.speed, speeds.gpuSpeed)
        XCTAssertEqual(speeds.phone(inBackground: true, cpuFits: false, hasStems: false).speed, 0)
        let back = speeds.phone(inBackground: true, cpuFits: true, hasStems: false)
        XCTAssertEqual(back.speed, 0.4)
        XCTAssertGreaterThan(back.firstStems, front.firstStems)
    }

    func testPhoneSpeedSurvivesSaving() {
        let defaults = UserDefaults(suiteName: "StemsPlannerTests")!
        defaults.removePersistentDomain(forName: "StemsPlannerTests")
        var speeds = PhoneStemsSpeed()
        speeds.add(speed: 2, onCPU: false, firstStems: 4)
        speeds.save(defaults)
        XCTAssertEqual(PhoneStemsSpeed.load(defaults), speeds)
        defaults.removePersistentDomain(forName: "StemsPlannerTests")
    }
}
