import CryptoKit
import Foundation

/// A hash of a file that stays the same when the file is copied: SHA-256 of its size, its first 256 KiB and its last
/// 256 KiB, as 32 hex digits. The iPhone app computes the same hash, so a song keeps its key and tempo after a copy, and
/// the folder sync can tell changed files apart without reading whole songs.
enum ContentHash {
    static let edge = 256 * 1024

    static func of(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var hasher = SHA256()
        hasher.update(data: Data("\(size)\n".utf8))
        do {
            try handle.seek(toOffset: 0)
            if size <= UInt64(edge * 2) {
                hasher.update(data: try handle.readToEnd() ?? Data())
            } else {
                hasher.update(data: try handle.read(upToCount: edge) ?? Data())
                try handle.seek(toOffset: size - UInt64(edge))
                hasher.update(data: try handle.read(upToCount: edge) ?? Data())
            }
        } catch {
            return nil
        }
        return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
