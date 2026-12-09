import CryptoKit
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "yt-dlp")

/// Newer yt-dlp releases, downloaded when a read or a download fails: sites change faster than the app does. The
/// release's `yt-dlp` file is a zip of yt-dlp's Python code (with yt-dlp-ejs), which Python imports as it is. It is
/// checked against the release's `SHA2-256SUMS`, kept in Application Support, and preferred over the copy in the app
/// while it is newer.
enum YTDLPUpdate {
    struct Installed: Equatable {
        var version: String
        var file: URL
    }

    enum Failure: Error, LocalizedError, Equatable {
        case noRelease
        case noChecksum
        case checksumMismatch

        var errorDescription: String? {
            switch self {
            case .noRelease: "GitHub named no yt-dlp release"
            case .noChecksum: "The release lists no checksum for yt-dlp"
            case .checksumMismatch: "The downloaded yt-dlp doesn't match the release's checksum"
            }
        }
    }

    static let repository = URL(string: "https://github.com/yt-dlp/yt-dlp/releases")!
    /// A release is checked at most this often, unless the check is asked for.
    static let interval: TimeInterval = 6 * 3600

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "yt-dlp")
    }

    private static let checkedKey = "ytdlpUpdateChecked"

    /// `2026.12.06` and `2026.12.6` are the same version.
    static func versionParts(_ text: String) -> [Int] {
        text.split(whereSeparator: { !$0.isNumber }).prefix(4).compactMap { Int($0) }
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = versionParts(candidate), b = versionParts(current)
        for (x, y) in zip(a, b) where x != y { return x > y }
        return a.count > b.count
    }

    /// The tag in the address that `releases/latest` redirects to: `…/releases/tag/2026.12.06`.
    static func tag(from url: URL) -> String? {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(of: "tag"), index + 1 < parts.count else { return nil }
        let tag = parts[index + 1]
        return versionParts(tag).count >= 3 ? tag : nil
    }

    /// The SHA-256 of `name` in a `SHA2-256SUMS` file: lines of `<hex>  <name>`.
    static func checksum(of name: String, in sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "*")) == name else { continue }
            let hex = parts[0].lowercased()
            if hex.count == 64, hex.allSatisfy(\.isHexDigit) { return hex }
        }
        return nil
    }

    static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The newest copy that was downloaded, if any.
    static func installed(in folder: URL = folder) -> Installed? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file -> Installed? in
            let name = file.lastPathComponent
            guard name.hasPrefix("yt-dlp-"), name.hasSuffix(".zip") else { return nil }
            return Installed(version: String(name.dropFirst(7).dropLast(4)), file: file)
        }.max { isNewer($1.version, than: $0.version) }
    }

    /// Writes a release into the folder after checking it, and removes the older copies. Python caches the files of a
    /// zip by its path, so each version has a name of its own.
    static func install(_ data: Data, version: String, sums: String, in folder: URL = folder) throws -> Installed {
        guard let expected = checksum(of: "yt-dlp", in: sums) else { throw Failure.noChecksum }
        guard sha256(of: data) == expected else { throw Failure.checksumMismatch }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "yt-dlp-\(version).zip")
        try data.write(to: file, options: .atomic)
        // Compared by name: a listing resolves links in the path (an app's container under /var is listed under
        // /private/var), so the listed URL of the new copy differs from `file`.
        for other in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where other.lastPathComponent != file.lastPathComponent {
            try? FileManager.default.removeItem(at: other)
        }
        return Installed(version: version, file: file)
    }

    /// Asks GitHub for the newest release and installs it when it is newer than `current`. Returns the new copy, or nil
    /// when there is nothing newer or it was checked a moment ago.
    static func check(current: String, force: Bool, session: URLSession = .shared) async throws -> Installed? {
        let defaults = UserDefaults.standard
        if !force, let last = defaults.object(forKey: checkedKey) as? Date, Date().timeIntervalSince(last) < interval { return nil }
        defaults.set(Date(), forKey: checkedKey)
        let (_, response) = try await session.data(from: repository.appending(path: "latest"))
        guard let final = response.url, let tag = tag(from: final) else { throw Failure.noRelease }
        guard isNewer(tag, than: current) else {
            log.notice("yt-dlp \(current, privacy: .public) is the newest")
            return nil
        }
        let base = repository.appending(path: "download").appending(path: tag)
        let (sums, _) = try await session.data(from: base.appending(path: "SHA2-256SUMS"))
        let (data, _) = try await session.data(from: base.appending(path: "yt-dlp"))
        let installed = try install(data, version: tag, sums: String(decoding: sums, as: UTF8.self))
        log.notice("downloaded yt-dlp \(tag, privacy: .public)")
        return installed
    }

    /// yt-dlp keeps a parsed copy of each YouTube player it solved challenges for, a few MB each, and YouTube changes
    /// its player every few days. Copies older than two weeks are removed.
    static func pruneCache(_ cache: URL) {
        let solver = cache.appending(path: "challenge-solver")
        let files = (try? FileManager.default.contentsOfDirectory(at: solver, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(modified) > 14 * 86400 { try? FileManager.default.removeItem(at: file) }
        }
    }
}
