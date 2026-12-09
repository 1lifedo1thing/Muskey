import Foundation

/// The order of the albums in CarPlay's grids. A car shows only so many covers, so the grid holds a part of the
/// library: a page of it in A–Z, or a new draw in Smart and Random.
enum CarPlayAlbumOrder: String, CaseIterable, Sendable {
    case alphabetical, smart, random

    var title: String {
        switch self {
        case .alphabetical: "A–Z"
        case .smart: "Smart"
        case .random: "Random"
        }
    }

    var next: CarPlayAlbumOrder {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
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
