import Foundation
import UIKit

extension MockServices {
    /// Failures that the gentle reminders are tested with: `--fail=download,keep,models,pair,record`.
    static let failing: Set<String> = Set(ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--fail=") }
        .map { $0.dropFirst(7).split(separator: ",").map(String.init) } ?? [])

    /// The songs face with everything on it (`--scenario=library`): Recents, a Queue, saved shifts, a kept and a
    /// cached Mac song, the Mac's song from another app, and a folder long enough for letter headings.
    static func library(_ model: AppModel) {
        let mac = model.mac as? MockMac
        let ranges: [String: (Double, Double)] = ["Salt and Cedar": (52, 69), "Copper Sky": (55, 72), "Night Ferry": (50, 66)]
        func withMelody(_ song: Song) -> Song {
            var song = song
            if let range = ranges[song.title] {
                song.melodyLow = range.0
                song.melodyHigh = range.1
            }
            return song
        }
        let singles = ["Amber Lane", "Arrowhead", "Backwater", "Bellwether", "Blue Hour", "Brightside", "Cinder", "Clearwater",
                       "Coastline", "Daybreak", "Driftwood", "Dusk Signal", "Échoes", "Embers", "Fairground", "Fieldglass",
                       "Firefly", "Foxglove", "Gaslight", "Glasshouse", "Halcyon", "Harrow", "Highwire", "Hollow Pine",
                       "Ironwood", "Juniper", "Kestrel", "Lamplight", "Lantern Bay", "Low Orbit", "Marigold", "Meridian",
                       "Moonrise", "Nightjar", "Northern Pike", "Oxbow", "Paper Moon", "Quarry", "Riverbend", "Saltmarsh",
                       "Signal Fire", "Silverline", "Tamarind", "Tidewater", "Undertow", "Vesper", "Willow Run", "Zephyr"]
        let keys = ["C", "Am", "G", "Em", "D", "Bm", "A", "F#m", "E", "C#m", "F", "Dm"]
        let loose = singles.enumerated().map { i, title in
            Song(id: "local:Singles/\(title).m4a", source: .local(path: "Singles/\(title).m4a"), title: title, artist: "Various",
                 album: "Singles", trackNumber: 0, discNumber: 1, duration: 150 + Double(i * 7 % 90), size: 5_000_000,
                 key: keys[i % keys.count], bpm: 90 + Double(i % 40))
        }
        model.library.localSongs = songs.filter(\.isLocal).map(withMelody) + loose
        model.library.macSongs = songs.filter { !$0.isLocal }.map(withMelody) + manyAlbums()
        mac?.songList = model.library.macSongs
        model.player.memory.save(SongMemory(semitones: 2), for: songs[1])
        model.player.memory.save(SongMemory(semitones: -3), for: songs[4])
        mac?.kept = [songs[5].id]
        mac?.cached = [songs[6].id]
        mac?.nowPlayingSong = Song(id: "stream:mock", source: .macStream(macID: "mock"), title: "Midnight Radio", artist: "Lumen Park",
                                   album: "", trackNumber: 0, discNumber: 1, duration: 214, size: 0, key: "Dm", bpm: 100)
        model.library.recentIDs = [songs[7].id, songs[1].id, songs[5].id, songs[8].id, songs[2].id]
        // The Queue is filled after the album starts, because starting another album clears it.
        Task {
            await model.player.play(songs[4], context: .album(id: songs[4].albumID))
            model.library.queueIDs = [songs[2].id, songs[6].id, songs[3].id]
        }
        model.face = .songs
    }

    /// With `--albums=N`, N more Mac albums of made-up artists and two folders without tags, for the grid of sleeves
    /// under letters.
    static func manyAlbums() -> [Song] {
        guard let count = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--albums=") }).flatMap({ Int($0.dropFirst(9)) })
        else { return [] }
        let artists = ["Amber Coast", "Arlo Finch", "Bellhop", "Birch & Bone", "Cassia", "Coral Static", "Delta Nine", "Ember Lane",
                       "Fenwick", "Glass Animals Club", "Harlow", "Ivory Tide", "Juno Reyes", "Kite Theory", "Lumen Park",
                       "Marlowe", "Nightjar", "Orla Quinn", "Pale Harbor", "Quill", "Rosewood", "Șerban Dinu", "Tamsin",
                       "Umber", "Velvet Moth", "Willa", "Yarrow", "Zola Blue", "4 Rooms"]
        let words = ["Low Light", "Paper Moon", "Satellites", "Gold Hour", "Undertow", "Northern", "Field Recordings", "Slow Burn",
                     "Afterglow", "Copper", "Driftwood", "Static", "Wildflower", "Second Wind", "Blue Room"]
        func song(_ title: String, artist: String?, album: String?, folder: String, n: Int) -> Song {
            let path = "Music/\(folder)/\(n) \(title).m4a"
            return Song(id: "mac:mock:\(path)", source: .mac(macID: "mock", songID: path), title: title, artist: artist ?? folder,
                        album: album ?? folder, trackNumber: n, discNumber: 1, duration: 200, size: 6_400_000, key: "Am", bpm: 100,
                        untagged: artist == nil)
        }
        var songs: [Song] = []
        for i in 0 ..< count {
            let artist = artists[i % artists.count]
            // Every title once, so a UI test can find each sleeve by its album.
            let album = words[(i * 7) % words.count] + (i < words.count ? "" : " \(i / words.count + 1)")
            for n in 1 ... 3 { songs.append(song("\(album) \(n)", artist: artist, album: album, folder: "\(artist)/\(album)", n: n)) }
        }
        for folder in ["2026-07-31_13-14-41", "Voice memos"] {
            for n in 1 ... 4 { songs.append(song("Take \(n)", artist: nil, album: nil, folder: folder, n: n)) }
        }
        return songs
    }

    /// A cover for the Mac's albums, so the songs face shows covers next to the empty ones of iPhone songs. The hue
    /// comes from the album's letters, so each album keeps its cover between launches.
    static func cover(for album: String) -> Data? {
        if let tone = toneCover(side: 300) { return tone.pngData() }
        let seed = album.unicodeScalars.reduce(7) { ($0 * 31 + Int($1.value)) % 360 }
        let hue = CGFloat(seed) / 360
        let size = CGSize(width: 300, height: 300)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let cg = context.cgContext
            let top = UIColor(hue: hue, saturation: 0.3, brightness: 0.62, alpha: 1)
            let bottom = UIColor(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.36, brightness: 0.3, alpha: 1)
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            UIColor(white: 1, alpha: 0.16).setStroke()
            cg.setLineWidth(6)
            for i in 0 ..< 6 {
                let r = CGFloat(40 + i * 22)
                cg.strokeEllipse(in: CGRect(x: 210 - r, y: 90 - r, width: r * 2, height: r * 2))
            }
        }
        return image.pngData()
    }

    /// With `--cover-tone=grey` every cover is a mid grey, and with `--cover-tone=bright` an almost white one, the two
    /// covers that the veil behind the lists has the most to do on, in the light and the dark appearance.
    static let coverTone = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--cover-tone=") }.map { String($0.dropFirst(13)) }

    static func toneCover(side: CGFloat) -> UIImage? {
        guard let tone = coverTone, tone == "grey" || tone == "bright" else { return nil }
        let grey = tone == "grey"
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { context in
            let cg = context.cgContext
            let top = grey ? UIColor(white: 0.6, alpha: 1) : UIColor(hue: 0.13, saturation: 0.06, brightness: 1, alpha: 1)
            let bottom = grey ? UIColor(white: 0.44, alpha: 1) : UIColor(hue: 0.11, saturation: 0.1, brightness: 0.95, alpha: 1)
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
            }
            (grey ? UIColor(white: 0.36, alpha: 1) : UIColor(white: 1, alpha: 1)).setFill()
            cg.fillEllipse(in: CGRect(x: side * 0.08, y: side * 0.5, width: side * 0.42, height: side * 0.42))
            UIColor(white: grey ? 0.7 : 0.88, alpha: 0.5).setStroke()
            cg.setLineWidth(side * 0.02)
            for i in 0 ..< 4 {
                let r = side * (0.12 + CGFloat(i) * 0.07)
                cg.strokeEllipse(in: CGRect(x: side * 0.7 - r, y: side * 0.3 - r, width: r * 2, height: r * 2))
            }
        }
    }
}
