import Accelerate
import Darwin
import Foundation
import os
import Synchronization

/// A clip file mapped into memory, read by the render thread and by Save. The pages come from the file as they are
/// read, so long recordings don't take their size in memory.
final class ClipData: @unchecked Sendable {
    let frames: Int64
    let samples: UnsafePointer<Float>?
    private let base: UnsafeMutableRawPointer?
    private let length: Int

    init?(url: URL) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        length = Int(info.st_size) / 4 * 4
        frames = Int64(length / 4)
        guard length > 0, let mapped = mmap(nil, length, PROT_READ, MAP_PRIVATE, fd, 0), mapped != MAP_FAILED else {
            base = nil
            samples = nil
            return
        }
        base = mapped
        samples = UnsafePointer(mapped.assumingMemoryBound(to: Float.self))
    }

    deinit {
        if let base { munmap(base, length) }
    }
}

/// One stretch of a clip for the render thread, its samples already mapped.
struct RenderPiece: @unchecked Sendable {
    let start: Int64
    let frames: Int64
    /// The piece's first frame.
    let samples: UnsafePointer<Float>
}

struct RenderLane: Sendable {
    var volume: Float
    /// The lane is silent from this frame on: the lane that a recording replaces, while it records.
    var muteFrom: Int64 = .max
    var pieces: [RenderPiece]
}

/// What the transport plays. The main actor makes a new one for every change and the render thread takes it at its
/// next buffer.
final class StudioProgram: @unchecked Sendable {
    /// A new generation starts the transport again at `start`; nil keeps its position and only swaps the lanes, for a
    /// volume or a take that changes while it plays.
    let generation: Int?
    let running: Bool
    let start: Int64
    let loop: Range<Int64>?
    /// Playback stops here, at the end of the recording. Nil while recording, which goes on past the end.
    let stopAt: Int64?
    let lanes: [RenderLane]
    /// The mapped files of the pieces, kept alive while the render thread reads them.
    let clips: [ClipData]

    init(generation: Int?, running: Bool, start: Int64, loop: Range<Int64>?, stopAt: Int64?, lanes: [RenderLane], clips: [ClipData]) {
        self.generation = generation
        self.running = running
        self.start = start
        self.loop = loop
        self.stopAt = stopAt
        self.lanes = lanes
        self.clips = clips
    }
}

/// The recording's clock and its playback, run by the output's render thread. Every buffer leaves a mark with its host
/// time and the timeline frame that it plays, so the recorder can place each microphone sample at the frame that was
/// heard when it was played: the input and the output share the host clock, and the marks are a buffer apart, so the
/// mapping never drifts.
final class StudioTransport: @unchecked Sendable {
    struct Mark: Equatable {
        var host: UInt64
        var frame: Int64
        var generation: Int
        /// Passes over the loop since the generation started.
        var pass: Int
        var advancing: Bool
    }

    struct Position: Equatable {
        var frame: Int64 = 0
        /// The host time at which `frame` is output.
        var host: UInt64 = 0
        var advancing = false
        var generation = 0
        /// Playback reached `stopAt`.
        var ended = false
        var pass = 0
    }

    static let capacity = 4096
    /// Short fades at the edges of every piece, so a cut between clips doesn't click.
    static let fadeFrames = 64

    let rate: Double
    let ticksPerFrame: Double

    private let marks: UnsafeMutablePointer<Mark>
    private let written = Atomic<Int>(0)
    private let pending = OSAllocatedUnfairLock<StudioProgram?>(initialState: nil)
    private let published = OSAllocatedUnfairLock(initialState: Position())

    // State that only the render thread reads and writes.
    private var program: StudioProgram?
    private var frame: Int64 = 0
    private var generation = 0
    private var pass = 0
    private var advancing = false
    private var ended = false

    init(rate: Double) {
        self.rate = rate
        ticksPerFrame = Self.ticksPerSecond / rate
        marks = .allocate(capacity: Self.capacity)
        marks.initialize(repeating: Mark(host: 0, frame: 0, generation: 0, pass: 0, advancing: false), count: Self.capacity)
    }

    deinit {
        marks.deinitialize(count: Self.capacity)
        marks.deallocate()
    }

    static let ticksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1e9 * Double(info.denom) / Double(info.numer)
    }()

    static func ticks(_ seconds: Double) -> UInt64 { UInt64(max(0, seconds) * ticksPerSecond) }

    /// Called by the main actor. The render thread takes the program at its next buffer.
    func schedule(_ program: StudioProgram) {
        pending.withLock { $0 = program }
    }

    var position: Position { published.withLock { $0 } }

    // MARK: Render thread

    /// Fills `out` (when given) with the mix of the lanes for the next `count` frames, which are output at `host`.
    func render(_ out: UnsafeMutablePointer<Float>?, count: Int, host: UInt64) {
        // The lock is only tried: when the main actor holds it, the new program waits for the next buffer.
        if let next = pending.withLockIfAvailable({ state -> StudioProgram? in
            defer { state = nil }
            return state
        }), let next {
            adopt(next)
        }
        if let out { out.initialize(repeating: 0, count: count) }
        mark(host: host)
        var done = 0
        while advancing, done < count {
            if let loop = program?.loop, frame >= loop.upperBound {
                frame = loop.lowerBound
                pass += 1
                mark(host: host &+ UInt64(Double(done) * ticksPerFrame))
            }
            var chunk = count - done
            if let loop = program?.loop, frame < loop.upperBound { chunk = min(chunk, Int(loop.upperBound - frame)) }
            if program?.loop == nil, let stopAt = program?.stopAt {
                if frame >= stopAt {
                    advancing = false
                    ended = true
                    mark(host: host &+ UInt64(Double(done) * ticksPerFrame))
                    break
                }
                chunk = min(chunk, Int(stopAt - frame))
            }
            if let out, let program { Self.mix(program.lanes, from: frame, count: chunk, into: out + done) }
            frame += Int64(chunk)
            done += chunk
        }
        let state = Position(frame: frame, host: host &+ UInt64(Double(count) * ticksPerFrame), advancing: advancing, generation: generation,
                             ended: ended, pass: pass)
        _ = published.withLockIfAvailable { $0 = state }
    }

    private func adopt(_ next: StudioProgram) {
        program = next
        guard let newGeneration = next.generation else { return }
        generation = newGeneration
        frame = next.start
        pass = 0
        advancing = next.running
        ended = false
    }

    private func mark(host: UInt64) {
        let index = written.load(ordering: .relaxed)
        marks[index % Self.capacity] = Mark(host: host, frame: frame, generation: generation, pass: pass, advancing: advancing)
        written.store(index + 1, ordering: .releasing)
    }

    // MARK: Reading the marks

    /// The mark in effect at `host` and the host time of the one after it, if any.
    func segment(at host: UInt64) -> (mark: Mark, next: UInt64?)? {
        let count = written.load(ordering: .acquiring)
        guard count > 0 else { return nil }
        var next: UInt64?
        // Old marks may be overwritten while they are read, so the search stays well inside the ring.
        var i = count - 1
        let oldest = max(0, count - Self.capacity + 64)
        while i >= oldest {
            let mark = marks[i % Self.capacity]
            if mark.host <= host { return (mark, next) }
            next = mark.host
            i -= 1
        }
        return nil
    }

    // MARK: Mixing

    /// Adds the lanes' frames `from..<from+count` into `out`, as heard: each piece at its lane's volume, with short
    /// fades at its edges.
    static func mix(_ lanes: [RenderLane], from: Int64, count: Int, into out: UnsafeMutablePointer<Float>) {
        let upper = from + Int64(count)
        for lane in lanes where lane.volume > 0 {
            let laneUpper = min(upper, lane.muteFrom)
            guard laneUpper > from else { continue }
            for piece in lane.pieces where piece.start < laneUpper && piece.start + piece.frames > from {
                let lower = max(from, piece.start), end = min(laneUpper, piece.start + piece.frames)
                add(piece, frames: lower ..< end, volume: lane.volume, into: out + Int(lower - from))
            }
        }
    }

    private static func add(_ piece: RenderPiece, frames: Range<Int64>, volume: Float, into out: UnsafeMutablePointer<Float>) {
        let fade = Int64(min(fadeFrames, Int(piece.frames / 2)))
        var i = frames.lowerBound - piece.start
        let last = frames.upperBound - piece.start
        var o = 0
        // The fade in, then the middle at full volume, then the fade out.
        while i < last, i < fade {
            out[o] += piece.samples[Int(i)] * volume * Float(i + 1) / Float(fade + 1)
            i += 1
            o += 1
        }
        let middleEnd = min(last, piece.frames - fade)
        if middleEnd > i {
            var v = volume
            vDSP_vsma(piece.samples + Int(i), 1, &v, out + o, 1, out + o, 1, vDSP_Length(middleEnd - i))
            o += Int(middleEnd - i)
            i = middleEnd
        }
        while i < last {
            out[o] += piece.samples[Int(i)] * volume * Float(piece.frames - i) / Float(fade + 1)
            i += 1
            o += 1
        }
    }
}
