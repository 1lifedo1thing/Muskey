import Compression
import Foundation

/// A stems file packed for sending to the iPhone, with every sample kept as it was.
///
/// Each channel is cut into blocks of about 24 seconds. In a block, a sample is stored as its difference from the line
/// through the two samples before it, zigzag coded so that a small difference of either sign has a high byte of zero.
/// The low bytes of the block come before its high bytes, and LZFSE compresses the block. Most instruments are silent
/// for long stretches and the rest change little from one sample to the next, so the stems of a song usually shrink to a
/// small part of their size. The blocks are packed and unpacked on all cores at once.
///
/// The packed file is the magic, the 64 bytes of the stems file's header as they were, then for each channel and each
/// of its blocks the length of the block as a 32-bit number and its bytes. A block whose length is twice its frames is
/// stored without LZFSE, for the rare block that LZFSE can't shrink.
enum StemsPack {
    static let magic = Array("MSKSPAK1".utf8)
    static let stemsMagic = Array("MSKSTEMS".utf8)
    static let stemsHeaderSize = 64
    static let blockFrames = 1 << 20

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

    /// The channels and frames that a stems file's header gives.
    private static func layout(_ header: UnsafeRawBufferPointer) -> (planes: Int, frames: Int) {
        (Int(header.loadUnaligned(fromByteOffset: 24, as: UInt32.self)), Int(header.loadUnaligned(fromByteOffset: 16, as: UInt64.self)))
    }

    /// Packs the stems file at `source` into `target`.
    static func pack(_ source: URL, to target: URL) throws {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        guard data.count >= stemsHeaderSize, Array(data.prefix(8)) == stemsMagic else { throw Failure(message: "Not a stems file") }
        let (planes, frames) = data.withUnsafeBytes { layout(UnsafeRawBufferPointer(rebasing: $0[0 ..< stemsHeaderSize])) }
        guard planes > 0, frames > 0, data.count == stemsHeaderSize + planes * frames * 2 else { throw Failure(message: "The stems are cut short") }

        let blocks = (frames + blockFrames - 1) / blockFrames
        let packed = Blocks(count: planes * blocks)
        defer { packed.free() }
        data.withUnsafeBytes { raw in
            let samples = raw.baseAddress!.advanced(by: stemsHeaderSize).assumingMemoryBound(to: Int16.self)
            DispatchQueue.concurrentPerform(iterations: planes * blocks) { index in
                let plane = index / blocks, block = index % blocks
                let start = block * blockFrames, count = min(blockFrames, frames - start)
                packed.set(index, encode(UnsafeBufferPointer(start: samples + plane * frames + start, count: count)))
            }
        }

        FileManager.default.createFile(atPath: target.path, contents: nil)
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data(magic) + data.prefix(stemsHeaderSize))
        for index in 0 ..< planes * blocks {
            let block = packed.get(index)
            var length = UInt32(block.count).littleEndian
            try handle.write(contentsOf: Data(bytes: &length, count: 4) + block)
        }
    }

    /// Unpacks the packed stems at `source` into a stems file at `target`.
    static func unpack(_ source: URL, to target: URL) throws {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        let start = magic.count
        guard data.count >= start + stemsHeaderSize, Array(data.prefix(start)) == magic else { throw Failure(message: "Not packed stems") }
        let header = data.subdata(in: start ..< start + stemsHeaderSize)
        let (planes, frames) = header.withUnsafeBytes { layout($0) }
        guard planes > 0, frames > 0, Array(header.prefix(8)) == stemsMagic else { throw Failure(message: "The packed stems have no header") }
        let blocks = (frames + blockFrames - 1) / blockFrames

        // Where each block starts in the packed file.
        var offsets: [(at: Int, length: Int)] = []
        offsets.reserveCapacity(planes * blocks)
        var at = start + stemsHeaderSize
        for _ in 0 ..< planes * blocks {
            guard at + 4 <= data.count else { throw Failure(message: "The packed stems are cut short") }
            let length = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) })
            guard at + 4 + length <= data.count else { throw Failure(message: "The packed stems are cut short") }
            offsets.append((at + 4, length))
            at += 4 + length
        }

        let descriptor = open(target.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        guard descriptor >= 0 else { throw Failure(message: "The stems can't be written") }
        defer { close(descriptor) }
        guard ftruncate(descriptor, off_t(stemsHeaderSize + planes * frames * 2)) == 0,
              header.withUnsafeBytes({ pwrite(descriptor, $0.baseAddress, stemsHeaderSize, 0) }) == stemsHeaderSize
        else { throw Failure(message: "The stems can't be written") }

        let failed = Blocks(count: 1)
        defer { failed.free() }
        data.withUnsafeBytes { raw in
            DispatchQueue.concurrentPerform(iterations: planes * blocks) { index in
                let plane = index / blocks, block = index % blocks
                let first = block * blockFrames, count = min(blockFrames, frames - first)
                let (blockAt, length) = offsets[index]
                var samples = [Int16](repeating: 0, count: count)
                let ok = samples.withUnsafeMutableBufferPointer { out in
                    decode(UnsafeRawBufferPointer(rebasing: raw[blockAt ..< blockAt + length]), into: out)
                }
                let offset = off_t(stemsHeaderSize + (plane * frames + first) * 2)
                let written = samples.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, count * 2, offset) }
                if !ok || written != count * 2 { failed.set(0, Data([1])) }
            }
        }
        guard failed.get(0).isEmpty else { throw Failure(message: "The packed stems are damaged") }
    }

    /// The differences of a block's samples, zigzag coded, low bytes first, compressed with LZFSE when that helps.
    static func encode(_ samples: UnsafeBufferPointer<Int16>) -> Data {
        let count = samples.count
        var bytes = [UInt8](repeating: 0, count: count * 2)
        var previous: Int32 = 0, before: Int32 = 0
        for i in 0 ..< count {
            let sample = Int32(samples[i])
            let difference = Int16(truncatingIfNeeded: sample - (2 * previous - before))
            let zigzag = UInt16(bitPattern: (difference &<< 1) ^ (difference >> 15))
            bytes[i] = UInt8(truncatingIfNeeded: zigzag)
            bytes[count + i] = UInt8(truncatingIfNeeded: zigzag >> 8)
            before = previous
            previous = sample
        }
        var out = [UInt8](repeating: 0, count: count * 2)
        let size = out.withUnsafeMutableBufferPointer { o in
            bytes.withUnsafeBufferPointer { i in compression_encode_buffer(o.baseAddress!, o.count, i.baseAddress!, i.count, nil, COMPRESSION_LZFSE) }
        }
        // A size of zero means that LZFSE needed more than the raw bytes.
        return size > 0 && size < count * 2 ? Data(out.prefix(size)) : Data(bytes)
    }

    /// The samples of a block that `encode` made.
    static func decode(_ block: UnsafeRawBufferPointer, into samples: UnsafeMutableBufferPointer<Int16>) -> Bool {
        let count = samples.count
        guard block.count > 0 else { return false }
        var bytes = [UInt8](repeating: 0, count: count * 2)
        if block.count == count * 2 {
            bytes.withUnsafeMutableBytes { $0.copyMemory(from: block) }
        } else {
            let size = bytes.withUnsafeMutableBufferPointer { o in
                compression_decode_buffer(o.baseAddress!, o.count, block.bindMemory(to: UInt8.self).baseAddress!, block.count, nil, COMPRESSION_LZFSE)
            }
            guard size == count * 2 else { return false }
        }
        var previous: Int32 = 0, before: Int32 = 0
        for i in 0 ..< count {
            let zigzag = UInt16(bytes[i]) | UInt16(bytes[count + i]) << 8
            let difference = Int16(bitPattern: (zigzag >> 1) ^ (0 &- (zigzag & 1)))
            let sample = Int16(truncatingIfNeeded: Int32(difference) + 2 * previous - before)
            samples[i] = sample
            before = previous
            previous = Int32(sample)
        }
        return true
    }

    /// Blocks written from several threads, each at its own index.
    private final class Blocks: @unchecked Sendable {
        private let storage: UnsafeMutableBufferPointer<Data>

        init(count: Int) {
            storage = .allocate(capacity: count)
            storage.initialize(repeating: Data())
        }

        func set(_ index: Int, _ data: Data) { storage[index] = data }
        func get(_ index: Int) -> Data { storage[index] }

        func free() {
            storage.deinitialize()
            storage.deallocate()
        }
    }
}
