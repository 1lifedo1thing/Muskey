import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Stream")

/// Reads the Mac's phone stream (`/api/stream`) into the core's stream ring: AAC-LC in ADTS frames when the Mac sends
/// `audio/aac`, 16-bit stereo PCM otherwise, at the rate in `X-Sample-Rate`, resampled to the engine's rate. The Mac
/// sends its output as it plays, so the ring only ever holds a moment of it; a stream that drops or goes quiet for four
/// seconds is opened again, waiting longer after each failure, as the web remote does.
final class StreamReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let core: EngineCore
    private let request: URLRequest
    private let queue = DispatchQueue(label: "muskey.stream", qos: .userInteractive)
    private var session: URLSession!
    private var task: URLSessionDataTask?
    private var stopped = false
    private var failures = 0
    private var lastData = Date()
    private var watchdog: DispatchSourceTimer?
    private var decoder: StreamDecoder?
    private var opened: ((Result<Void, Error>) -> Void)?
    /// Frames written into the ring, for the tests.
    private(set) var framesWritten = 0

    init(core: EngineCore, url: URL, headers: [String: String]) {
        self.core = core
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        self.request = request
        super.init()
        let operations = OperationQueue()
        operations.underlyingQueue = queue
        operations.maxConcurrentOperationCount = 1
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = .infinity
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: operations)
    }

    /// Connects, and returns once the Mac answered with the stream, or throws when the first connection fails.
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                opened = { continuation.resume(with: $0) }
                connect()
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 1, repeating: 1)
                timer.setEventHandler { [weak self] in self?.check() }
                timer.resume()
                watchdog = timer
            }
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            watchdog?.cancel()
            watchdog = nil
            task?.cancel()
            task = nil
            session.invalidateAndCancel()
            if let opened {
                self.opened = nil
                opened(.failure(CancellationError()))
            }
        }
    }

    private func connect() {
        guard !stopped else { return }
        lastData = Date()
        decoder = nil
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
    }

    private func reconnect() {
        guard !stopped else { return }
        task?.cancel()
        task = nil
        failures += 1
        let wait = min(5.0, 0.3 * pow(2, Double(min(failures, 5))))
        log.info("stream: connecting again in \(wait, format: .fixed(precision: 1)) s")
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in self?.connect() }
    }

    /// Nothing came for four seconds, which a stream that stalled somewhere between the Mac and the phone does.
    private func check() {
        guard !stopped, task != nil, Date().timeIntervalSince(lastData) > 4 else { return }
        log.info("stream: nothing for four seconds")
        reconnect()
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard dataTask === task else { return completionHandler(.cancel) }
        let http = response as? HTTPURLResponse
        guard let http, http.statusCode == 200 else {
            let status = http?.statusCode ?? 0
            completionHandler(.cancel)
            if let opened {
                self.opened = nil
                opened(.failure(URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "The Mac answered \(status)"])))
                stopped = true
            } else {
                reconnect()
            }
            return
        }
        let rate = (http.value(forHTTPHeaderField: "X-Sample-Rate")).flatMap(Double.init) ?? 48000
        let aac = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("audio/aac")
        decoder = StreamDecoder(aac: aac, rate: rate)
        failures = 0
        lastData = Date()
        if let opened {
            self.opened = nil
            opened(.success(()))
        }
        completionHandler(.allow)
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === task, let decoder else { return }
        lastData = Date()
        decoder.push(data) { left, right, count in
            var at = 0
            while at < count {
                let n = me_stream_write(core.pointer, left + at, right + at, count - at)
                if n == 0 { break }
                at += n
            }
            framesWritten += at
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task, !stopped else { return }
        if let opened {
            self.opened = nil
            stopped = true
            opened(.failure(error ?? URLError(.networkConnectionLost)))
            return
        }
        log.info("stream: ended (\(error?.localizedDescription ?? "closed by the Mac", privacy: .public))")
        reconnect()
    }
}

/// Turns the bytes of the stream into stereo frames at the engine's rate.
final class StreamDecoder {
    private let aac: Bool
    private let rate: Double
    private var pending = Data()
    private var aacFormat: AVAudioFormat?
    private var aacDecoder: AVAudioConverter?
    private var aacInput: AVAudioCompressedBuffer?
    private let pcm: AVAudioFormat
    private let decoded: AVAudioPCMBuffer
    private var resampler: AVAudioConverter?
    private var resampled: AVAudioPCMBuffer?

    init(aac: Bool, rate: Double) {
        self.aac = aac
        self.rate = rate
        pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        decoded = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 8192)!
        if rate != engineRate, let out = AVAudioFormat(standardFormatWithSampleRate: engineRate, channels: 2) {
            resampler = AVAudioConverter(from: pcm, to: out)
            resampler?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            resampled = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: 16384)
        }
    }

    /// Adds bytes, and hands every frame that they complete to `take`.
    func push(_ data: Data, take: (UnsafePointer<Float>, UnsafePointer<Float>, Int) -> Void) {
        pending.append(data)
        if aac { decodeADTS(take) } else { decodePCM(take) }
    }

    private func decodePCM(_ take: (UnsafePointer<Float>, UnsafePointer<Float>, Int) -> Void) {
        let frames = min(pending.count / 4, Int(decoded.frameCapacity))
        guard frames > 0 else { return }
        let left = decoded.floatChannelData![0], right = decoded.floatChannelData![1]
        pending.withUnsafeBytes { raw in
            for i in 0 ..< frames {
                left[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: Int16.self))) / 32768
                right[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4 + 2, as: Int16.self))) / 32768
            }
        }
        pending.removeFirst(frames * 4)
        decoded.frameLength = AVAudioFrameCount(frames)
        deliver(take)
        if pending.count >= 4 { decodePCM(take) }
    }

    private static let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    private func decodeADTS(_ take: (UnsafePointer<Float>, UnsafePointer<Float>, Int) -> Void) {
        while pending.count >= 7 {
            let start = pending.startIndex
            // Lost bytes: skip to the next sync word.
            guard pending[start] == 0xFF, pending[start + 1] & 0xF6 == 0xF0 else {
                if let next = pending.dropFirst().firstIndex(of: 0xFF) { pending.removeSubrange(start ..< next) } else { pending.removeAll() }
                continue
            }
            let b1 = pending[start + 1], b2 = pending[start + 2], b3 = pending[start + 3], b4 = pending[start + 4], b5 = pending[start + 5]
            let header = b1 & 1 == 1 ? 7 : 9
            let length = Int(b3 & 3) << 11 | Int(b4) << 3 | Int(b5) >> 5
            guard length > header else {
                pending.removeFirst()
                continue
            }
            guard pending.count >= length else { return }
            let rateIndex = Int(b2 >> 2) & 0xF
            let channels = Int(b2 & 1) << 2 | Int(b3 >> 6)
            if aacDecoder == nil, rateIndex < Self.rates.count {
                setUpAAC(rate: Self.rates[rateIndex], channels: max(1, channels))
            }
            let packet = pending.subdata(in: start + header ..< start + length)
            pending.removeFirst(length)
            decodePacket(packet, take)
        }
    }

    private func setUpAAC(rate: Double, channels: Int) {
        var description = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: UInt32(MPEG4ObjectID.AAC_LC.rawValue),
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0
        )
        guard let format = AVAudioFormat(streamDescription: &description),
              let decoder = AVAudioConverter(from: format, to: pcm) else { return }
        aacFormat = format
        aacDecoder = decoder
        aacInput = AVAudioCompressedBuffer(format: format, packetCapacity: 1, maximumPacketSize: 8192)
    }

    private func decodePacket(_ packet: Data, _ take: (UnsafePointer<Float>, UnsafePointer<Float>, Int) -> Void) {
        guard let decoder = aacDecoder, let input = aacInput, packet.count <= 8192 else { return }
        packet.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        input.packetDescriptions?[0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        var given = false
        decoded.frameLength = 0
        var error: NSError?
        let status = decoder.convert(to: decoded, error: &error) { _, outStatus in
            if given {
                outStatus.pointee = .noDataNow
                return nil
            }
            given = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error, decoded.frameLength > 0 else { return }
        deliver(take)
    }

    private func deliver(_ take: (UnsafePointer<Float>, UnsafePointer<Float>, Int) -> Void) {
        guard let resampler, let resampled else {
            take(decoded.floatChannelData![0], decoded.floatChannelData![1], Int(decoded.frameLength))
            return
        }
        var given = false
        resampled.frameLength = 0
        var error: NSError?
        let status = resampler.convert(to: resampled, error: &error) { [decoded] _, outStatus in
            if given {
                outStatus.pointee = .noDataNow
                return nil
            }
            given = true
            outStatus.pointee = .haveData
            return decoded
        }
        guard status != .error, resampled.frameLength > 0 else { return }
        take(resampled.floatChannelData![0], resampled.floatChannelData![1], Int(resampled.frameLength))
    }
}
