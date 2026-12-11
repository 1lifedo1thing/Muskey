import Foundation

extension MockServices {
    /// With `--shelves`, songs that links downloaded one at a time, without track numbers: Ada Vale's Singles and Live,
    /// and an album of four of them, Open Water, which has Full Album. With `--keys-missing`, Open Water also has Analyze.
    static func shelves(_ model: AppModel) {
        func song(_ title: String, album: String, at path: String? = nil, noAlbum: Bool = false, _ i: Int) -> Song {
            let file = path ?? "Ada Vale - \(title).m4a"
            return Song(id: "local:\(file)", source: .local(path: file), title: title, artist: "Ada Vale", album: album, trackNumber: 0,
                        discNumber: 1, duration: 190 + Double(i * 13 % 50), size: 5_200_000,
                        key: keysMissing ? nil : ["Am", "C", "G", "E"][i % 4], bpm: keysMissing ? nil : 96 + Double(i * 3),
                        untagged: false, albumFromFolder: noAlbum)
        }
        let loose = [
            song("Harbour Song", album: "Harbour Song", 0),
            song("Night Swim", album: "iPhone", noAlbum: true, 1),
            song("Lamplighter", album: "Lamplighter - Single", 2),
            song("Paper Lanterns (Live at the Harbour Hall)", album: "Harbour Hall Sessions", 3),
            song("Glass Orchard - Live", album: "Glass Orchard", 4),
            song("Open Water", album: "Open Water", 5),
            song("Undertow", album: "Open Water", 6),
            song("Lighthouse", album: "Open Water", 7),
            song("Breakwater", album: "Open Water", 8),
        ]
        model.library.localSongs += loose
    }
}
