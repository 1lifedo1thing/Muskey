import AVFoundation
import UIKit

/// Cover art of songs and albums: read from the file's tags for iPhone songs, asked from the Mac for Mac songs, and
/// kept in memory by album.
@MainActor
final class ArtworkStore {
    private var cache: [String: UIImage] = [:]
    private var missing: Set<String> = []
    private var pending: [String: Task<UIImage?, Never>] = [:]
    weak var mac: MacService?

    func cached(_ song: Song) -> UIImage? { cache[song.albumID] }

    func image(for song: Song) async -> UIImage? {
        let key = song.albumID
        if let image = cache[key] { return image }
        if missing.contains(key) { return nil }
        if let task = pending[key] { return await task.value }
        let task = Task { [mac] () -> UIImage? in
            switch song.source {
            case let .local(path):
                return await Self.embedded(in: Library.folder.appendingPathComponent(path))
            case .mac, .macStream:
                if let file = mac?.cachedFile(for: song), let image = await Self.embedded(in: file) { return image }
                return await mac?.cover(for: song).flatMap(UIImage.init(data:))
            }
        }
        pending[key] = task
        let image = await task.value
        pending[key] = nil
        if let image { cache[key] = image } else { missing.insert(key) }
        return image
    }

    nonisolated static func embedded(in file: URL) async -> UIImage? {
        let asset = AVURLAsset(url: file)
        guard let items = try? await asset.load(.commonMetadata) else { return nil }
        for item in items where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue), let image = UIImage(data: data) { return image }
        }
        return nil
    }
}
