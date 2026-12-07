import Accelerate
import AVFoundation
import Foundation

/// The engine's rate: the stems model's, so the stems mix into the song without being resampled.
let engineRate = 44100.0

/// A flag that one thread sets and others read.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// A song decoded into memory at the engine's rate, as the core plays it. A thread decodes it from the start while it
/// plays; the core waits in silence at a place that isn't decoded yet. The memory goes once the last reference does,
/// which the engine keeps until no render can still read it.
final class SongBuffer: @unchecked Sendable {
    let pointer: OpaquePointer
    let url: URL
    /// Frames that the file says it holds at the engine's rate. Compressed files can come out a little shorter.
    let expectedFrames: Int
    private let cancelled = Flag()
    private let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var failure: Error?
    private var waiters: [(frames: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var _peak: Float = 0

    init(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard file.length > 0, rate > 0 else { throw CocoaError(.fileReadCorruptFile) }
        self.url = url
        expectedFrames = Int((Double(file.length) * engineRate / rate).rounded(.up))
        // Some room past the length that the file gives, which can be short for a VBR MP3 without a header.
        pointer = me_song_create(UInt64(expectedFrames + Int(engineRate)))
        let thread = Thread { [self] in decode(file) }
        thread.qualityOfService = .userInitiated
        thread.name = "Muskey decoder"
        thread.start()
    }

    deinit {
        cancelled.set()
        me_song_destroy(pointer)
    }

    var decoded: Int { Int(me_song_decoded(pointer)) }
    var finished: Bool { me_song_finished(pointer) != 0 }
    /// The song's length once it is decoded, and the length that the file gives until then.
    var frames: Int { finished ? Int(me_song_length(pointer)) : expectedFrames }
    var duration: TimeInterval { Double(frames) / engineRate }
    var left: UnsafeMutablePointer<Float> { me_song_left(pointer) }
    var right: UnsafeMutablePointer<Float> { me_song_right(pointer) }
    /// The loudest sample of the song, once it is decoded.
    var peak: Float { lock.withLock { _peak } }
    var error: Error? { lock.withLock { failure } }

    func cancel() { cancelled.set() }

    /// Waits until `frames` are decoded or the decoding ended.
    func wait(for frames: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if finished || decoded >= frames {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append((frames, continuation))
            lock.unlock()
        }
    }

    func waitUntilFinished() async { await wait(for: .max) }

    private func published(_ count: Int, finished: Bool) {
        lock.lock()
        let ready = waiters.filter { finished || count >= $0.frames }
        waiters.removeAll { finished || count >= $0.frames }
        lock.unlock()
        ready.forEach { $0.continuation.resume() }
    }

    private func decode(_ file: AVAudioFile) {
        let inFormat = file.processingFormat
        let channels = Int(inFormat.channelCount)
        let capacity = expectedFrames + Int(engineRate)
        let left: UnsafeMutablePointer<Float> = me_song_left(pointer), right: UnsafeMutablePointer<Float> = me_song_right(pointer)
        let chunk: AVAudioFrameCount = 32768
        var written = 0

        func take(_ buffer: AVAudioPCMBuffer) {
            guard let data = buffer.floatChannelData else { return }
            let n = min(Int(buffer.frameLength), capacity - written)
            guard n > 0 else { return }
            (left + written).update(from: data[0], count: n)
            (right + written).update(from: buffer.format.channelCount > 1 ? data[1] : data[0], count: n)
            written += n
            me_song_set_decoded(pointer, UInt64(written))
            published(written, finished: false)
        }

        do {
            guard let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk) else { throw CocoaError(.fileReadUnknown) }
            if inFormat.sampleRate == engineRate, channels <= 2 {
                while !cancelled.isSet, written < capacity {
                    try file.read(into: input, frameCount: chunk)
                    if input.frameLength == 0 { break }
                    take(input)
                }
            } else {
                // A resampler, which also mixes more than two channels down to two.
                guard let outFormat = AVAudioFormat(standardFormatWithSampleRate: engineRate, channels: channels == 1 ? 1 : 2),
                      let converter = AVAudioConverter(from: inFormat, to: outFormat),
                      let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(Double(chunk) * engineRate / inFormat.sampleRate) + 1024)
                else { throw CocoaError(.fileReadUnknown) }
                converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
                if channels > 2 { converter.downmix = true }
                var ended = false
                var readError: Error?
                while !cancelled.isSet, written < capacity {
                    var conversionError: NSError?
                    let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
                        if ended {
                            outStatus.pointee = .endOfStream
                            return nil
                        }
                        do {
                            try file.read(into: input, frameCount: chunk)
                        } catch {
                            readError = error
                        }
                        if input.frameLength == 0 {
                            ended = true
                            outStatus.pointee = .endOfStream
                            return nil
                        }
                        outStatus.pointee = .haveData
                        return input
                    }
                    if let readError { throw readError }
                    if status == .error { throw conversionError ?? CocoaError(.fileReadUnknown) }
                    take(output)
                    if status == .endOfStream || (ended && output.frameLength == 0) { break }
                }
            }
        } catch {
            lock.withLock { failure = error }
        }
        if !cancelled.isSet, written > 0 {
            var peakLeft: Float = 0, peakRight: Float = 0
            vDSP_maxmgv(left, 1, &peakLeft, vDSP_Length(written))
            vDSP_maxmgv(right, 1, &peakRight, vDSP_Length(written))
            lock.withLock { _peak = max(peakLeft, peakRight) }
        }
        me_song_finish(pointer, UInt64(written))
        published(written, finished: true)
        done.signal()
    }
}
