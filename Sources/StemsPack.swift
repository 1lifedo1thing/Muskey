import Accelerate
import AVFoundation
import Foundation

/// A stems file packed for sending to the iPhone, with each stem encoded as AAC.
///
/// The stems come from songs that are compressed already, and they add up to the song without cancelling each other.
/// The noise that AAC leaves in a stem stays under that stem, alone and in the mix, the same way it stays under the
/// sound of a compressed song. At `bitrate` for each stem, the packed stems take a small part of the stems file, and
/// the stems are encoded and decoded on all cores at once.
///
/// The packed file is the magic, the 64 bytes of the stems file's header as they were, the number of stems as a 32-bit
/// number, then each stem as an M4A file after its length as a 64-bit number. The stems file that comes out of it has
/// the same header and length as the one that went in.
enum StemsPack {
    static let magic = Array("MSKSAAC1".utf8)
    static let stemsMagic = Array("MSKSTEMS".utf8)
    static let stemsHeaderSize = 64
    static let bitrate = 128_000

    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The first bytes of a file.
    static func starts(_ url: URL, with bytes: [UInt8]) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: bytes.count) else { return false }
        return Array(head) == bytes
    }

    static func isPacked(_ url: URL) -> Bool { starts(url, with: magic) }
    static func isStems(_ url: URL) -> Bool { starts(url, with: stemsMagic) }

    /// The channels and frames that a stems file's header gives, or nil for numbers that no song has, as in a header
    /// that arrived garbled, which would overflow the sizes counted from them.
    private static func layout(_ header: UnsafeRawBufferPointer) -> (planes: Int, frames: Int)? {
        let planes = Int(header.loadUnaligned(fromByteOffset: 24, as: UInt32.self))
        guard let frames = Int(exactly: header.loadUnaligned(fromByteOffset: 16, as: UInt64.self)),
              planes > 0, planes <= 64, frames > 0, frames <= Int(UInt32.max)
        else { return nil }
        return (planes, frames)
    }

    /// Packs the stems file at `source` into `target`.
    static func pack(_ source: URL, to target: URL, bitrate: Int = bitrate) throws {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        guard data.count >= stemsHeaderSize, Array(data.prefix(8)) == stemsMagic else { throw Failure(message: "Not a stems file") }
        guard case let (planes, frames)? = data.withUnsafeBytes({ layout(UnsafeRawBufferPointer(rebasing: $0[0 ..< stemsHeaderSize])) }),
              planes % 2 == 0, data.count == stemsHeaderSize + planes * frames * 2
        else {
            throw Failure(message: "The stems are cut short")
        }
        let stems = planes / 2
        let folder = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = (0 ..< stems).map { folder.appendingPathComponent("\($0).m4a") }
        let failures = Failures(count: stems)
        defer { failures.free() }
        data.withUnsafeBytes { raw in
            let samples = raw.baseAddress!.advanced(by: stemsHeaderSize).assumingMemoryBound(to: Int16.self)
            DispatchQueue.concurrentPerform(iterations: stems) { stem in
                do {
                    try encode(left: samples + stem * 2 * frames, right: samples + (stem * 2 + 1) * frames, frames: frames, to: files[stem],
                               bitrate: bitrate)
                } catch {
                    failures.set(stem, error.localizedDescription)
                }
            }
        }
        if let failed = failures.first { throw Failure(message: "The stems couldn't be encoded: \(failed)") }

        FileManager.default.createFile(atPath: target.path, contents: nil)
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }
        var count = UInt32(stems).littleEndian
        try handle.write(contentsOf: Data(magic) + data.prefix(stemsHeaderSize) + Data(bytes: &count, count: 4))
        for file in files {
            let encoded = try Data(contentsOf: file)
            var length = UInt64(encoded.count).littleEndian
            try handle.write(contentsOf: Data(bytes: &length, count: 8) + encoded)
        }
    }

    /// Unpacks the packed stems at `source` into a stems file at `target`.
    static func unpack(_ source: URL, to target: URL) throws {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        let start = magic.count
        guard data.count >= start + stemsHeaderSize + 4, Array(data.prefix(start)) == magic else {
            throw Failure(message: "The packed stems are cut short")
        }
        let header = data.subdata(in: start ..< start + stemsHeaderSize)
        let stems = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: start + stemsHeaderSize, as: UInt32.self))) }
        guard case let (planes, frames)? = header.withUnsafeBytes({ layout($0) }), stems * 2 == planes, Array(header.prefix(8)) == stemsMagic else {
            throw Failure(message: "The packed stems have no header")
        }

        let folder = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var files: [URL] = []
        var at = start + stemsHeaderSize + 4
        for stem in 0 ..< stems {
            guard at + 8 <= data.count else { throw Failure(message: "The packed stems are cut short") }
            let length = Int(exactly: data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt64.self)) }) ?? -1
            guard length > 0, length <= data.count - at - 8 else { throw Failure(message: "The packed stems are cut short") }
            let file = folder.appendingPathComponent("\(stem).m4a")
            try data.subdata(in: at + 8 ..< at + 8 + length).write(to: file)
            files.append(file)
            at += 8 + length
        }

        let descriptor = open(target.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        guard descriptor >= 0 else { throw Failure(message: "The stems can't be written") }
        defer { close(descriptor) }
        // The zeros that ftruncate leaves are silence, for a stem that decodes a few frames short.
        guard ftruncate(descriptor, off_t(stemsHeaderSize + planes * frames * 2)) == 0,
              header.withUnsafeBytes({ pwrite(descriptor, $0.baseAddress, stemsHeaderSize, 0) }) == stemsHeaderSize
        else { throw Failure(message: "The stems can't be written") }

        let failures = Failures(count: stems)
        defer { failures.free() }
        DispatchQueue.concurrentPerform(iterations: stems) { stem in
            do {
                try decode(files[stem], frames: frames, descriptor: descriptor, planes: (stem * 2, stem * 2 + 1))
            } catch {
                failures.set(stem, error.localizedDescription)
            }
        }
        if let failed = failures.first { throw Failure(message: "The packed stems couldn't be decoded: \(failed)") }
    }

    private static func encode(left: UnsafePointer<Int16>, right: UnsafePointer<Int16>, frames: Int, to url: URL, bitrate: Int) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: bitrate,
            AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_VariableConstrained, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 1 << 16
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk)),
              let channels = buffer.floatChannelData
        else { throw Failure(message: "No buffer for the encoder") }
        // Full scale in the stems file is full scale for the encoder: the stems file's scale stays in its header.
        var factor: Float = 1.0 / 32768
        var at = 0
        while at < frames {
            let count = min(chunk, frames - at)
            for (channel, source) in [(0, left), (1, right)] {
                vDSP_vflt16(source + at, 1, channels[channel], 1, vDSP_Length(count))
                vDSP_vsmul(channels[channel], 1, &factor, channels[channel], 1, vDSP_Length(count))
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
            at += count
        }
        // The encoder writes the end of the file when the file is closed.
        file.close()
    }

    private static func decode(_ url: URL, frames: Int, descriptor: Int32, planes: (Int, Int)) throws {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 1 << 16
        guard file.processingFormat.channelCount == 2,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk)),
              let channels = buffer.floatChannelData
        else { throw Failure(message: "A packed stem isn't stereo") }
        var samples = [Int16](repeating: 0, count: chunk)
        var factor: Float = 32768, low: Float = -32768, high: Float = 32767
        var at = 0
        while at < frames {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(chunk, frames - at)))
            let count = Int(buffer.frameLength)
            guard count > 0 else { break }
            for (channel, plane) in [(0, planes.0), (1, planes.1)] {
                vDSP_vsmul(channels[channel], 1, &factor, channels[channel], 1, vDSP_Length(count))
                vDSP_vclip(channels[channel], 1, &low, &high, channels[channel], 1, vDSP_Length(count))
                vDSP_vfixr16(channels[channel], 1, &samples, 1, vDSP_Length(count))
                let offset = off_t(stemsHeaderSize + (plane * frames + at) * 2)
                guard samples.withUnsafeBytes({ pwrite(descriptor, $0.baseAddress, count * 2, offset) }) == count * 2 else {
                    throw Failure(message: "The stems can't be written")
                }
            }
            at += count
        }
    }

    /// Errors of the stems encoded or decoded on several threads, each at its own index.
    private final class Failures: @unchecked Sendable {
        private let storage: UnsafeMutableBufferPointer<String?>

        init(count: Int) {
            storage = .allocate(capacity: count)
            storage.initialize(repeating: nil)
        }

        func set(_ index: Int, _ message: String) { storage[index] = message }
        var first: String? { storage.lazy.compactMap(\.self).first }

        func free() {
            storage.deinitialize()
            storage.deallocate()
        }
    }
}
