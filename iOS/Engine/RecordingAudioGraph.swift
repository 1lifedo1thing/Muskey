import Accelerate
import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Studio")

/// A sound file played in place of the microphone, in real time, for the simulator and for tests: the simulator has no
/// microphone that works reliably. `--studio-input=<file in the app's Documents>` sets it at launch.
enum StudioDebugInput {
    struct Source: Sendable {
        var samples: [Float]
        var rate: Double
        /// Starts over at the end; otherwise silence follows.
        var loops = true
    }

    /// Set by tests. Wins over the launch argument.
    nonisolated(unsafe) static var override: Source?

    static let fromLaunch: Source? = {
        guard let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--studio-input=") }) else { return nil }
        let path = String(argument.dropFirst("--studio-input=".count))
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : StudioFolders.documents.appendingPathComponent(path)
        guard let (samples, rate) = EssentiaAnalyzer.mono(url, seconds: 600) else {
            log.error("studio: --studio-input couldn't read \(url.lastPathComponent, privacy: .public)")
            return nil
        }
        return Source(samples: samples, rate: rate)
    }()

    static var current: Source? { override ?? fromLaunch }
}

/// The time that the live values are read at: the host clock, or the clock that tests move.
final class StudioClock: @unchecked Sendable {
    private let lock = NSLock()
    private var manual: UInt64?

    init(manual: UInt64? = nil) { self.manual = manual }

    func now() -> UInt64 { lock.withLock { manual } ?? mach_absolute_time() }

    func advance(_ ticks: UInt64) { lock.withLock { manual = (manual ?? 0) &+ ticks } }
}

/// The AVAudioEngine of the recording screen: the microphone's tap, the transport as a source node, and the microphone
/// into the output for the headphones while recording.
@MainActor
final class StudioAudioGraph {
    let engine = AVAudioEngine()
    private let source: AVAudioSourceNode
    private var monitorMixer: AVAudioMixerNode?
    private var feeder: DispatchSourceTimer?
    private let usesMicrophone: Bool

    init(transport: StudioTransport, pipeline: StudioInputPipeline, outputMeter: StudioMeter, voiceIsolation: Bool,
         debug: StudioDebugInput.Source?, muted: Bool) throws {
        usesMicrophone = debug == nil
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: transport.rate, channels: 1, interleaved: false)!
        source = AVAudioSourceNode(format: format) { _, timestamp, frameCount, data -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(data)
            guard let out = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let host = timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : mach_absolute_time()
            transport.render(out, count: Int(frameCount), host: host)
            for b in buffers.indices.dropFirst() {
                buffers[b].mData?.assumingMemoryBound(to: Float.self).update(from: out, count: Int(frameCount))
            }
            return noErr
        }
        engine.attach(source)
        try engine.connectNode(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = muted ? 0 : 1
        // What plays, for the level and the dots while playing.
        try source.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, when in
            guard let samples = Self.mono(buffer) else { return }
            let host = when.isHostTimeValid ? when.hostTime : mach_absolute_time()
            samples.withUnsafeBufferPointer { outputMeter.take($0, host: host) }
        }

        if let debug {
            startFeeder(debug, pipeline: pipeline)
            return
        }
        let input = engine.inputNode
        if voiceIsolation {
            try input.setVoiceProcessingEnabled(true)
            // Voice processing would turn down the lanes that play during an overdub, so ducking is kept at its minimum.
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw MicError.noInput }
        let monitor = AVAudioMixerNode()
        engine.attach(monitor)
        try engine.connectNode(input, to: monitor, format: inputFormat)
        try engine.connectNode(monitor, to: engine.mainMixerNode, format: nil)
        monitor.outputVolume = 0
        monitorMixer = monitor
        let inputRate = inputFormat.sampleRate
        try input.installAudioTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, when in
            guard let samples = Self.mono(buffer) else { return }
            let duration = Double(buffer.frameLength) / inputRate
            let host = when.isHostTimeValid ? when.hostTime : mach_absolute_time() &- StudioTransport.ticks(duration)
            pipeline.take(samples, rate: inputRate, host: host)
        }
    }

    func start() throws {
        engine.prepare()
        try engine.start()
    }

    func stop() {
        feeder?.cancel()
        feeder = nil
        source.removeTap(onBus: 0)
        if usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
    }

    var isRunning: Bool { engine.isRunning }

    /// The microphone in the headphones, 0 to turn it off.
    func setMonitor(_ volume: Float) {
        monitorMixer?.outputVolume = volume
    }

    /// Plays the debug source into the pipeline as the microphone would, a block every 21 ms.
    private func startFeeder(_ debug: StudioDebugInput.Source, pipeline: StudioInputPipeline) {
        let block = 1024
        let interval = Double(block) / debug.rate
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "muskey.studio.debug-input", qos: .userInteractive))
        var position = 0
        var due = mach_absolute_time()
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(2))
        timer.setEventHandler {
            // Every block that is due by now, as a block captured in the interval before it.
            let now = mach_absolute_time()
            while due &+ StudioTransport.ticks(interval) <= now {
                var chunk = [Float](repeating: 0, count: block)
                for i in 0 ..< block {
                    if position >= debug.samples.count {
                        guard debug.loops, !debug.samples.isEmpty else { break }
                        position = 0
                    }
                    chunk[i] = debug.samples[position]
                    position += 1
                }
                pipeline.take(chunk, rate: debug.rate, host: due)
                due &+= StudioTransport.ticks(interval)
            }
        }
        timer.resume()
        feeder = timer
    }

    /// A tap's buffer of Float32 samples mixed to one channel.
    nonisolated static func mono(_ buffer: AVReadOnlyAudioPCMBuffer) -> [Float]? {
        let count = buffer.frameLength
        let format = buffer.format
        guard count > 0, format.commonFormat == .pcmFormatFloat32 else { return nil }
        let channels = Int(format.channelCount)
        return buffer.withUnsafeAudioBufferList { list -> [Float]? in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            var out = [Float](repeating: 0, count: count)
            if format.isInterleaved {
                guard let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return nil }
                for c in 0 ..< channels { vDSP_vadd(out, 1, data + c, vDSP_Stride(channels), &out, 1, vDSP_Length(count)) }
            } else {
                for b in buffers.indices {
                    guard let data = buffers[b].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    vDSP_vadd(out, 1, data, 1, &out, 1, vDSP_Length(count))
                }
            }
            if channels > 1 {
                var scale = 1 / Float(channels)
                vDSP_vsmul(out, 1, &scale, &out, 1, vDSP_Length(count))
            }
            return out
        }
    }

    // MARK: Audio session

    /// Recording and playback together, out of the speaker unless headphones are on, AirPods included. AirPods that
    /// record in full bandwidth are offered as a microphone; without that support iOS ignores the option, and the
    /// call-quality Bluetooth profile, which would also lower the playback's quality, is never used.
    static func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .bluetoothHighQualityRecording])
        try? session.setPreferredSampleRate(48000)
        // Short buffers keep the microphone in the headphones close to the playing.
        try? session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
    }

    /// The player's session, as the microphone recording leaves it.
    static func restoreSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
    }

    static var sessionRate: Double {
        let rate = AVAudioSession.sharedInstance().sampleRate
        return rate > 0 ? rate : 48000
    }

    /// Headphones of any kind are the output, so the microphone can play into them without feedback.
    static var headphones: Bool {
        let kinds: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { kinds.contains($0.portType) }
    }

    /// From the moment a sound is played to the moment the microphone's answer to it is captured: the output's and the
    /// input's latency, and one I/O buffer.
    static var roundTrip: TimeInterval {
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--studio-latency=") }),
           let seconds = Double(argument.dropFirst("--studio-latency=".count)) {
            return seconds
        }
        let session = AVAudioSession.sharedInstance()
        return session.inputLatency + session.outputLatency + session.ioBufferDuration
    }
}
