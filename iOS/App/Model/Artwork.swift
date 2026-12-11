import AVFoundation
import CryptoKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Cover art of songs and albums: read from the file's tags for iPhone songs, asked from the Mac for Mac songs.
///
/// A cover is decoded, trimmed of black bars (see CoverTrim) and scaled to the size that the screen shows once per album,
/// away from the main thread, never kept at the size of the scan in the file (a 3000 px cover takes 36 MB once drawn).
/// Two sizes stay in memory under a cost limit, and the large one is written to Caches, so a cover is read from a
/// song's tags or asked from the Mac once, not on every launch.
@MainActor
final class ArtworkStore {
    /// The longest side of a cover in pixels: the record on the largest iPhone, the lock screen and CarPlay.
    nonisolated static let largePixels = 1024
    /// Song rows, album sleeves and the mini player, up to about 130 points wide.
    nonisolated static let smallPixels = 400

    private let large = ArtworkStore.cache(megabytes: 48)
    private let small = ArtworkStore.cache(megabytes: 24)
    /// Small covers of the riffle with their sleeve's styles drawn in, about as many as the riffle shows at once.
    private let worn = ArtworkStore.cache(megabytes: 24)
    private var missing: Set<String> = []
    private var pending: [String: Task<UIImage?, Never>] = [:]
    private var pendingSmall: [String: Task<UIImage?, Never>] = [:]
    private var pendingWorn: [String: Task<UIImage?, Never>] = [:]
    weak var mac: MacService?

    init() {
        Task.detached(priority: .background) { Self.sweepDisk() }
    }

    private static func cache(megabytes: Int) -> NSCache<NSString, UIImage> {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = megabytes << 20
        return cache
    }

    private static func cost(of image: UIImage) -> Int {
        image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
    }

    /// The large cover, when it is in memory already.
    func cached(_ song: Song) -> UIImage? { large.object(forKey: song.coverID as NSString) }

    /// The small cover, or the large one, when either is in memory already.
    func cachedThumbnail(_ song: Song) -> UIImage? {
        small.object(forKey: song.coverID as NSString) ?? cached(song)
    }

    /// The cover at up to `largePixels`, for the record, the lock screen and CarPlay.
    func image(for song: Song) async -> UIImage? {
        let key = song.coverID
        if let image = large.object(forKey: key as NSString) { return image }
        if missing.contains(key) { return nil }
        if let task = pending[key] { return await task.value }
        let task = Task { [mac] () -> UIImage? in
            if let image = await Self.fromDisk(key: key, pixels: Self.largePixels) { return image }
            guard let data = await Self.source(of: song, mac: mac) else { return nil }
            return await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let image = Self.prepared(data) else { return nil }
                Self.writeToDisk(image, key: key)
                return image
            }.value
        }
        pending[key] = task
        let image = await task.value
        pending[key] = nil
        if let image {
            large.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
        } else if asked(song) {
            missing.insert(key)
        }
        return image
    }

    /// The cover's source was asked: the song's file, or a Mac that answers. A cover of a Mac that doesn't answer
    /// isn't counted as missing, so it is asked again once the Mac answers.
    private func asked(_ song: Song) -> Bool {
        guard let id = song.macID else { return true }
        guard let mac, let info = mac.mac(id: id) else { return false }
        return mac.status(of: info) == .connected
    }

    /// The cover at up to `smallPixels`, for song rows, album sleeves and the mini player.
    func thumbnail(for song: Song) async -> UIImage? {
        let key = song.coverID
        if let image = small.object(forKey: key as NSString) { return image }
        if missing.contains(key) { return nil }
        if let task = pendingSmall[key] { return await task.value }
        let task = Task { () -> UIImage? in
            if let image = await Self.fromDisk(key: key, pixels: Self.smallPixels) { return image }
            // Not on disk yet: the large cover is made first, which writes it there.
            guard let large = await self.image(for: song) else { return nil }
            return await Self.fromDisk(key: key, pixels: Self.smallPixels) ?? large
        }
        pendingSmall[key] = task
        let image = await task.value
        pendingSmall[key] = nil
        if let image { small.setObject(image, forKey: key as NSString, cost: Self.cost(of: image)) }
        return image
    }

    /// The small cover with the styles of its album's sleeve drawn in, when it is in memory already.
    func cachedWorn(_ song: Song, wear: SleeveWear) -> UIImage? {
        worn.object(forKey: Self.wornKey(song, wear) as NSString)
    }

    /// The small cover with the styles of its album's sleeve drawn in, for the riffle. The styles are drawn once,
    /// away from the main thread, and the riffle then only moves the picture.
    func wornThumbnail(for song: Song, wear: SleeveWear) async -> UIImage? {
        let key = Self.wornKey(song, wear)
        if let image = worn.object(forKey: key as NSString) { return image }
        if let task = pendingWorn[key] { return await task.value }
        let task = Task { () -> UIImage? in
            guard let plain = await self.thumbnail(for: song) else { return nil }
            guard let cover = plain.cgImage else { return plain }
            return await Task.detached(priority: .userInitiated) { () -> UIImage? in
                SleeveStyleDrawing.draw(cover, wear: wear, pixels: Self.smallPixels).map { UIImage(cgImage: $0) }
            }.value ?? plain
        }
        pendingWorn[key] = task
        let image = await task.value
        pendingWorn[key] = nil
        if let image { worn.setObject(image, forKey: key as NSString, cost: Self.cost(of: image)) }
        return image
    }

    private static func wornKey(_ song: Song, _ wear: SleeveWear) -> String { song.coverID + "\u{1F}" + wear.id }

    /// The encoded cover: from the file's tags, or from the Mac.
    private static func source(of song: Song, mac: MacService?) async -> Data? {
        switch song.source {
        case let .local(path):
            return await embeddedData(in: Library.folder.appendingPathComponent(path))
        case .mac, .macStream:
            if let file = mac?.cachedFile(for: song), let data = await embeddedData(in: file) { return data }
            return await mac?.cover(for: song)
        }
    }

    nonisolated static func embeddedData(in file: URL) async -> Data? {
        let asset = AVURLAsset(url: file)
        guard let items = try? await asset.load(.commonMetadata) else { return nil }
        for item in items where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue) { return data }
        }
        return nil
    }

    /// The cover upright, without the black bars of a video thumbnail and cropped to a square, so the songs face, the
    /// record, CarPlay and the Lock Screen all show it filled, at no more than `largePixels` and already decoded.
    nonisolated static func prepared(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              // Twice the final size, so a 16:9 thumbnail still has enough pixels once its bars are cropped.
              let decoded = thumbnail(of: source, pixels: largePixels * 2)
        else { return nil }
        let trimmed = CoverTrim.filled(decoded)
        return UIImage(cgImage: scaled(trimmed ?? decoded, to: largePixels, redraw: trimmed != nil))
    }

    /// Scales the image down to `pixels` on its longest side. A crop shares the memory of the whole image, so a cropped
    /// image is drawn into its own bitmap even when it is small enough.
    private nonisolated static func scaled(_ image: CGImage, to pixels: Int, redraw: Bool) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > pixels || redraw else { return image }
        let scale = min(1, Double(pixels) / Double(longest))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private nonisolated static func thumbnail(of source: CGImageSource, pixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: Disk

    /// Covers on disk, trimmed and at `largePixels`, as JPEG. In Caches, so iOS may empty it when storage runs low.
    private nonisolated static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Covers", isDirectory: true)
    /// The disk cache stays under this size; the covers used longest ago go first.
    private nonisolated static let diskLimit = 120 << 20

    private nonisolated static func file(for key: String) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".jpg")
    }

    private nonisolated static func fromDisk(key: String, pixels: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let url = file(for: key)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = thumbnail(of: source, pixels: pixels)
            else { return nil }
            // Marks it as used, for the sweep.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return UIImage(cgImage: image)
        }.value
    }

    private nonisolated static func writeToDisk(_ image: UIImage, key: String) {
        guard let cg = image.cgImage else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(file(for: key) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    /// Keeps the disk cache under `diskLimit`, once per launch, at background priority.
    private nonisolated static func sweepDisk() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        let entries = files.compactMap { url -> (url: URL, size: Int, used: Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.used > $1.used }
        var total = 0
        for entry in entries {
            total += entry.size
            if total > diskLimit { try? FileManager.default.removeItem(at: entry.url) }
        }
    }
}
