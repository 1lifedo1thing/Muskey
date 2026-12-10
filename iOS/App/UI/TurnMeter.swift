import os
import QuartzCore
import SwiftUI
import UIKit

/// Measures each page turn. Every turn is an animation interval of signposts, which Instruments and the hitch metrics
/// of XCTest read. With `--turn-meter`, it also notes the time of every step that the turn drew on the main thread,
/// and writes how many there were and the longest gap between two of them to the log, to the console of a launch from
/// Xcode or `devicectl --console`, and to a probe that the UI tests read. It needs no mocks, so a turn can be timed
/// on an iPhone with its own library and its own Page turn setting.
@MainActor
@Observable
final class TurnMeter {
    static let shared = TurnMeter()
    static let counting = ProcessInfo.processInfo.arguments.contains("--turn-meter")
    /// `--turn-clock` adds a display link that notes every frame that the screen asked of the main thread, to show
    /// stalls around the start of a turn. It asks for the screen's top rate, so it is off by default: on an iPhone with
    /// ProMotion it would hold the screen at 120 Hz by itself, and the steps would no longer show the rate that the turn
    /// gets.
    static let clocked = counting && ProcessInfo.processInfo.arguments.contains("--turn-clock")

    private static let signposter = OSSignposter(subsystem: "com.lowtechguys.Muskey", category: "PageTurn")

    /// The last turn: steps, steps a second, mean and longest gap in milliseconds, and the screen's top rate.
    private(set) var summary = ""
    @ObservationIgnored private var interval: OSSignpostIntervalState?
    @ObservationIgnored private var steps: [CFTimeInterval] = []
    @ObservationIgnored private var end: Task<Void, Never>?
    @ObservationIgnored private var lastProgress = -1.0
    @ObservationIgnored private var started: CFTimeInterval = 0
    /// The first steps of the turn: milliseconds since the face changed, and how far the turn was.
    @ObservationIgnored private var head: [(ms: Double, progress: Double)] = []
    /// The frames that the screen asked of the main thread from the change of face on, in milliseconds since the
    /// change, from a clock that runs all the time. The first one is the last frame before the change.
    @ObservationIgnored private var ticks: [Double] = []
    @ObservationIgnored private var lastTick: CFTimeInterval = 0
    @ObservationIgnored private var clock: CADisplayLink?
    @ObservationIgnored private var target = ""
    /// Named events, such as a layout of a face's host, with their times: the summary counts them during the turn and
    /// in the half second before it, while nothing turned.
    @ObservationIgnored private var events: [(name: String, at: CFTimeInterval)] = []

    /// A turn starts and lasts about `duration` seconds. `to` names the face that it turns to, and for the songs face
    /// the view that it shows (the vinyl cabinet or the grid), which the summary starts with.
    func begin(duration: Double, to: String = "") {
        target = to
        end?.cancel()
        if let interval { Self.signposter.endInterval("Turn", interval) }
        interval = Self.signposter.beginAnimationInterval("Turn", id: Self.signposter.makeSignpostID())
        steps = []
        head = []
        lastProgress = -1
        started = CACurrentMediaTime()
        ticks = [(lastTick - started) * 1000]

        if Self.clocked, clock == nil {
            let link = CADisplayLink(target: TickTarget(self), selector: #selector(TickTarget.tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            clock = link
        }
        end = Task { [weak self] in
            // Long enough for the spring to settle, which it does in about its duration.
            try? await Task.sleep(for: .seconds(duration + 0.15))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    /// The front side of the page was drawn at a new point of the turn.
    func step(_ progress: Double) {
        guard Self.counting, interval != nil, progress != lastProgress else { return }
        lastProgress = progress
        let now = CACurrentMediaTime()
        steps.append(now)
        if head.isEmpty { Self.signposter.emitEvent("First step") }
        if head.count < 5 { head.append(((now - started) * 1000, progress)) }
    }

    func note(_ name: String) {
        guard Self.counting else { return }
        events.append((name, CACurrentMediaTime()))
        if events.count > 2000 { events.removeFirst(1000) }
    }

    /// `name=during/before` for each kind of event.
    private func eventCounts(until now: CFTimeInterval) -> String {
        let names = Set(events.map(\.name)).sorted()
        return names.map { name in
            let during = events.count { $0.name == name && $0.at >= started && $0.at <= now }
            let before = events.count { $0.name == name && $0.at >= started - 0.45 && $0.at < started }
            return "\(name)=\(during)/\(before)"
        }.joined(separator: "|")
    }

    /// Library/Caches/turn-meter.txt, which starts empty at each launch with `--turn-meter`.
    static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("turn-meter.txt")
    private static var fileStarted = false

    private static func appendToFile(_ line: String) {
        if !fileStarted {
            fileStarted = true
            try? Data().write(to: file)
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    fileprivate func tick() {
        lastTick = CACurrentMediaTime()
        guard interval != nil, ticks.count < 8 else { return }
        ticks.append((lastTick - started) * 1000)
    }

    private func finish() {
        if let interval { Self.signposter.endInterval("Turn", interval) }
        interval = nil
        guard Self.counting, steps.count > 1 else { return }
        let gaps = zip(steps.dropFirst(), steps).map { ($0 - $1) * 1000 }
        let span = steps.last! - steps.first!
        let rate = Double(steps.count - 1) / span
        let mean = gaps.reduce(0, +) / Double(gaps.count)
        let fps = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.maximumFramesPerSecond }.first ?? 60
        // Gaps longer than one and a half frames of the screen's top rate are frames that the turn missed.
        let frame = 1000 / Double(fps)
        let late = gaps.enumerated().filter { $0.element > frame * 1.5 }
        let where_ = late.map { String(format: "%d:%.0f", $0.offset, $0.element) }.joined(separator: ",")
        // From the change of face to the first step that it drew.
        let first = (steps.first! - started) * 1000
        let start = head.map { String(format: "%.0f@%.3f", $0.ms, $0.progress) }.joined(separator: ",")
        let frames = ticks.map { String(format: "%.0f", $0) }.joined(separator: ",")
        summary = String(format: "to=%@|steps=%d|rate=%.0f|mean=%.1f|max=%.1f|missed=%d|first=%.0f|late=%@|head=%@|ticks=%@|%@|fps=%d",
                         target, steps.count, rate, mean, gaps.max() ?? 0, late.count, first, where_, start, frames,
                         eventCounts(until: CACurrentMediaTime()), fps)
        // Notice, since the system keeps notices in its log store and drops info lines. Standard error isn't buffered,
        // so a console sees each line as soon as the turn ends. The file in Caches can be copied off an iPhone after the
        // run, also without a console.
        Logger(subsystem: "com.lowtechguys.Muskey", category: "PageTurn").notice("turn \(self.summary, privacy: .public)")
        let line = "turn \(summary)\n"
        FileHandle.standardError.write(Data(line.utf8))
        Self.appendToFile(line)
    }
}

/// Holds the meter weakly, since a display link keeps its target.
private final class TickTarget: NSObject {
    weak var meter: TurnMeter?
    init(_ meter: TurnMeter) { self.meter = meter }
    @MainActor @objc func tick() { meter?.tick() }
}

extension TurnMeter {
    /// `--turn-loop=N` (mock launches only) turns the page N times, every 1.5 seconds, for a profile of the turn
    /// without a UI test that keeps the app busy.
    static func loop(_ model: AppModel) async {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--mock"),
              let count = arguments.first(where: { $0.hasPrefix("--turn-loop=") }).flatMap({ Int($0.dropFirst(12)) }) else { return }
        for _ in 0 ..< count {
            try? await Task.sleep(for: .seconds(1.5))
            model.face = model.face == .player ? .songs : .player
        }
    }
}

/// The last turn's numbers, for the UI tests (`--turn-meter` only).
struct TurnMeterProbe: View {
    var body: some View {
        if TurnMeter.counting {
            let text = TurnMeter.shared.summary
            Text(verbatim: text)
                .font(.system(size: 1))
                .frame(width: 2, height: 2)
                .clipped()
                .opacity(0.02)
                .allowsHitTesting(false)
                .accessibilityLabel(Text(verbatim: text))
                .accessibilityIdentifier("turnMeter")
        }
    }
}
