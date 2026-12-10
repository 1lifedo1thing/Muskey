import Foundation

/// How the songs face shows its albums, in every order: as a grid of sleeves, or as the vinyl cabinet, the riffle of
/// sleeves that fills the face. Automatic shows the grid in A–Z and the vinyl cabinet in Smart and Random.
enum AlbumView: String, CaseIterable, Identifiable, Sendable {
    case automatic, grid, cabinet

    var id: String { rawValue }

    var name: String {
        switch self {
        case .automatic: "Automatic"
        case .grid: "Grid"
        case .cabinet: "Vinyl cabinet"
        }
    }

    /// The vinyl cabinet shows for albums in this order, and the grid otherwise.
    func cabinet(for order: AlbumOrder) -> Bool {
        switch self {
        case .automatic: order != .alphabetical
        case .grid: false
        case .cabinet: true
        }
    }
}

/// The order of the albums in CarPlay's grids and on the songs face. A car shows only so many covers, so its grid
/// holds a part of the library: a page of it in A–Z, or a new draw in Smart and Random. The songs face shows every
/// album, under letters in A–Z, or in the order of the last draw.
enum AlbumOrder: String, CaseIterable, Sendable {
    case alphabetical, smart, random

    var title: String {
        switch self {
        case .alphabetical: "A–Z"
        case .smart: "Smart"
        case .random: "Random"
        }
    }

    var next: AlbumOrder {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    /// A new order for Smart or Random, as album ids.
    static func draw(_ albums: [Album], _ order: AlbumOrder, plays: (Album) -> Int) -> [String] {
        if let seed = testSeed {
            var random = SeededGenerator(state: seed)
            return draw(albums, order, plays: plays, using: &random)
        }
        var random = SystemRandomNumberGenerator()
        return draw(albums, order, plays: plays, using: &random)
    }

    private static func draw(_ albums: [Album], _ order: AlbumOrder, plays: (Album) -> Int, using random: inout some RandomNumberGenerator)
        -> [String] {
        let drawn = order == .smart ? smart(albums, plays: plays, using: &random) : albums.shuffled(using: &random)
        return drawn.map(\.id)
    }

    /// With mocks, `--album-seed=7` draws the same order on every launch, so screenshots of the sleeves can be compared.
    private static let testSeed: UInt64? = {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--mock") else { return nil }
        return args.first { $0.hasPrefix("--album-seed=") }.flatMap { UInt64($0.dropFirst(13)) }
    }()

    /// SplitMix64, which gives the same numbers for the same seed.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The albums in the order of a draw, followed by the albums that came after it.
    static func arrange(_ albums: [Album], drawn: [String]) -> [Album] {
        let byID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let seen = Set(drawn)
        return drawn.compactMap { byID[$0] } + albums.filter { !seen.contains($0.id) }
    }

    /// Albums played often and albums never played, in turns, so a grid has both familiar and new music. Played
    /// albums are drawn with odds that grow with their plays, the others at random. Once one kind runs out, the
    /// other fills the rest.
    static func smart(_ albums: [Album], plays: (Album) -> Int, using random: inout some RandomNumberGenerator) -> [Album] {
        var played: [(album: Album, key: Double)] = []
        var fresh: [Album] = []
        for album in albums {
            let count = plays(album)
            if count > 0 {
                // A weighted draw without repeats: each album's key is a random number raised to 1 / weight, and the
                // largest keys come first.
                let u = Double.random(in: Double.ulpOfOne ..< 1, using: &random)
                played.append((album, pow(u, 1 / Double(count))))
            } else {
                fresh.append(album)
            }
        }
        let familiar = played.sorted { $0.key > $1.key }.map(\.album)
        fresh.shuffle(using: &random)
        var order: [Album] = []
        order.reserveCapacity(albums.count)
        for i in 0 ..< max(familiar.count, fresh.count) {
            if i < familiar.count { order.append(familiar[i]) }
            if i < fresh.count { order.append(fresh[i]) }
        }
        return order
    }
}
