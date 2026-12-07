import Compression
import Foundation

/// Unpacks the zipped models. iOS has no `ditto`, and Foundation reads no zip files, so this reads the central
/// directory and inflates each file with the Compression framework, a megabyte at a time, since the weights of the
/// stems model are hundreds of megabytes. Only stored and deflated files are read, which is what `ditto -c -k` writes.
enum ZipArchive {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Entry: Equatable {
        var path: String
        var method: UInt16
        var compressedSize: UInt64
        var size: UInt64
        var headerOffset: UInt64
        var isDirectory: Bool { path.hasSuffix("/") }
    }

    /// The files and folders in the archive, from its central directory.
    static func entries(of url: URL) throws -> [Entry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        // The end record is 22 bytes, after which a comment of up to 64 KB can follow.
        let tail = min(length, 22 + 65535 + 20)
        try handle.seek(toOffset: length - tail)
        guard let end = try handle.read(upToCount: Int(tail)) else { throw Failure(message: "The archive is empty") }
        guard let record = lastIndex(of: 0x0605_4B50, in: end) else { throw Failure(message: "The archive has no end record") }
        var count = UInt64(end.u16(record + 10))
        var directorySize = UInt64(end.u32(record + 12))
        var directoryOffset = UInt64(end.u32(record + 16))
        // Zip64 keeps the real values in a record of its own, which a locator just before the end record points at.
        if count == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF, record >= 20, end.u32(record - 20) == 0x0706_4B50 {
            try handle.seek(toOffset: end.u64(record - 20 + 8))
            guard let zip64 = try handle.read(upToCount: 56), zip64.count == 56, zip64.u32(0) == 0x0606_4B50 else {
                throw Failure(message: "The archive's zip64 record can't be read")
            }
            count = zip64.u64(32)
            directorySize = zip64.u64(40)
            directoryOffset = zip64.u64(48)
        }
        try handle.seek(toOffset: directoryOffset)
        guard let directory = try handle.read(upToCount: Int(directorySize)), directory.count == Int(directorySize) else {
            throw Failure(message: "The archive's directory is cut short")
        }

        var entries: [Entry] = []
        var at = 0
        for _ in 0 ..< count {
            guard at + 46 <= directory.count, directory.u32(at) == 0x0201_4B50 else { throw Failure(message: "The archive's directory is damaged") }
            let method = directory.u16(at + 10)
            var compressed = UInt64(directory.u32(at + 20))
            var size = UInt64(directory.u32(at + 24))
            let nameLength = Int(directory.u16(at + 28)), extraLength = Int(directory.u16(at + 30)), commentLength = Int(directory.u16(at + 32))
            var offset = UInt64(directory.u32(at + 42))
            guard at + 46 + nameLength + extraLength <= directory.count else { throw Failure(message: "The archive's directory is damaged") }
            let name = String(decoding: directory[directory.startIndex + at + 46 ..< directory.startIndex + at + 46 + nameLength], as: UTF8.self)
            // The zip64 extra field holds, in this order, the sizes and the offset that didn't fit in 32 bits.
            var extra = at + 46 + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let id = directory.u16(extra), fieldLength = Int(directory.u16(extra + 2))
                if id == 0x0001 {
                    var field = extra + 4
                    if size == 0xFFFF_FFFF { size = directory.u64(field); field += 8 }
                    if compressed == 0xFFFF_FFFF { compressed = directory.u64(field); field += 8 }
                    if offset == 0xFFFF_FFFF { offset = directory.u64(field) }
                }
                extra += 4 + fieldLength
            }
            entries.append(Entry(path: name, method: method, compressedSize: compressed, size: size, headerOffset: offset))
            at += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    /// Unpacks every file of the archive into `folder`. Paths that would leave the folder are refused.
    static func extract(_ url: URL, to folder: URL) throws {
        let entries = try entries(of: url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let root = folder.standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for entry in entries {
            let parts = entry.path.split(separator: "/")
            guard !entry.path.hasPrefix("/"), !parts.contains(".."), !parts.isEmpty else { throw Failure(message: "The archive holds a path outside its folder") }
            // ditto keeps the resource forks of a Mac in __MACOSX, which nothing here reads.
            if parts.first == "__MACOSX" { continue }
            let target = root.appending(path: parts.joined(separator: "/"))
            if entry.isDirectory {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try handle.seek(toOffset: entry.headerOffset)
            guard let header = try handle.read(upToCount: 30), header.count == 30, header.u32(0) == 0x0403_4B50 else {
                throw Failure(message: "The archive's entry \(entry.path) is damaged")
            }
            try handle.seek(toOffset: entry.headerOffset + 30 + UInt64(header.u16(26)) + UInt64(header.u16(28)))
            FileManager.default.createFile(atPath: target.path, contents: nil)
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            switch entry.method {
            case 0: try copy(entry.compressedSize, from: handle, to: output)
            case 8: try inflate(entry.compressedSize, from: handle, to: output)
            default: throw Failure(message: "The archive's entry \(entry.path) is compressed with method \(entry.method)")
            }
            guard try output.offset() == entry.size else { throw Failure(message: "The archive's entry \(entry.path) came out of the wrong size") }
        }
    }

    private static let chunk = 1 << 20

    private static func copy(_ count: UInt64, from input: FileHandle, to output: FileHandle) throws {
        var left = count
        while left > 0 {
            guard let data = try input.read(upToCount: Int(min(left, UInt64(chunk)))), !data.isEmpty else { throw Failure(message: "The archive is cut short") }
            try output.write(contentsOf: data)
            left -= UInt64(data.count)
        }
    }

    /// Raw DEFLATE, which is what Compression calls ZLIB.
    private static func inflate(_ count: UInt64, from input: FileHandle, to output: FileHandle) throws {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Failure(message: "The decompressor can't start")
        }
        defer { compression_stream_destroy(stream) }
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { out.deallocate() }
        var left = count
        var finished = false
        while !finished {
            let data = left > 0 ? (try input.read(upToCount: Int(min(left, UInt64(chunk)))) ?? Data()) : Data()
            if left > 0, data.isEmpty { throw Failure(message: "The archive is cut short") }
            left -= UInt64(data.count)
            let last = left == 0
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                stream.pointee.src_ptr = bytes.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(out)
                stream.pointee.src_size = bytes.count
                repeat {
                    stream.pointee.dst_ptr = out
                    stream.pointee.dst_size = chunk
                    let status = compression_stream_process(stream, last ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                    guard status != COMPRESSION_STATUS_ERROR else { throw Failure(message: "The archive's data is damaged") }
                    let produced = chunk - stream.pointee.dst_size
                    if produced > 0 { try output.write(contentsOf: Data(bytes: out, count: produced)) }
                    if status == COMPRESSION_STATUS_END { finished = true; break }
                    // Without new input, the decoder stops once it has nothing more to give.
                    if stream.pointee.src_size == 0, produced < chunk, !last { break }
                } while true
            }
            if last, !finished { throw Failure(message: "The archive's data ends early") }
        }
    }

    private static func lastIndex(of signature: UInt32, in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        for index in stride(from: data.count - 22, through: 0, by: -1) where data.u32(index) == signature { return index }
        return nil
    }
}

private extension Data {
    func u16(_ at: Int) -> UInt16 { UInt16(self[startIndex + at]) | UInt16(self[startIndex + at + 1]) << 8 }
    func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(u16(at + 2)) << 16 }
    func u64(_ at: Int) -> UInt64 { UInt64(u32(at)) | UInt64(u32(at + 4)) << 32 }
}
