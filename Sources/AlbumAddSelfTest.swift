import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// For `--selftest` and `--links-selftest`: Add Album's names, numbers, matching and covers, without the network. And
/// `--add-album <link> --add-album-to <folder>`, which adds one album into a folder over the network.
enum AlbumAddSelfTest {
    static func run(report: (Bool, String) -> Void) {
        let kinds = ["https://music.youtube.com/browse/MPREb_DysYPhLwfgT", "https://music.youtube.com/playlist?list=OLAK5uy_mfg6NA2Q6rWf2THgxCy4kLKAu7gSy0OrA",
                     "https://www.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", "https://open.spotify.com/album/5uRdvUR7xCnHmUW8n64n9y?si=x",
                     "spotify:album:5uRdvUR7xCnHmUW8n64n9y", "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M",
                     "https://www.youtube.com/watch?v=abc&list=RDabc", "https://www.youtube.com/watch?v=abc", "https://example.com/playlist?list=PLx"]
            .map { AlbumNames.kind(of: $0) }
        report(kinds == [.youtubeMusicAlbum, .youtubeMusicAlbum, .youtubePlaylist, .spotifyAlbum, .spotifyAlbum, nil, nil, nil, nil],
               "album links      \(kinds.map { $0.map { "\($0)" } ?? "none" })")

        let titles = ["Revolution 909 (Official Audio)", "Around the World [HD]", "Sâc! (feat. Spike)", "It Never Entered My Mind (Remastered 1998)",
                      "Get Lucky (Official Music Video) [4K]", "Papercut (Live at BBC1)", "Lose Yourself (Lyrics)"].map(AlbumNames.cleanTitle)
        report(titles == ["Revolution 909", "Around the World", "Sâc! (feat. Spike)", "It Never Entered My Mind (Remastered 1998)", "Get Lucky",
                          "Papercut (Live at BBC1)", "Lose Yourself"], "album titles     \(titles)")

        let video = AlbumNames.song(title: "Daft Punk - Da Funk (Official Video)", channel: "Daft Punk")
        let topic = AlbumNames.song(title: "Fresh - Remastered", channel: "Daft Punk - Topic", plain: true)
        report(video.title == "Da Funk" && video.artist == "Daft Punk" && topic.title == "Fresh - Remastered" && topic.artist == "Daft Punk",
               "album songs      \(video) \(topic)")

        let names = [AlbumNames.fileName(title: "Where Did My Apple Fall?", track: 8), AlbumNames.fileName(title: "Animalul din mine", track: 3, disc: 2, discs: 2),
                     AlbumNames.fileName(title: "Intro", track: nil), AlbumNames.folder(albumArtist: "Justin Timberlake", album: "The 20/20 Experience"),
                     AlbumNames.safeName(".hidden: \"quoted\" | piped")]
        report(names == ["08 Where Did My Apple Fall_.m4a", "2-03 Animalul din mine.m4a", "Intro.m4a", "Justin Timberlake/The 20_20 Experience",
                         "_hidden_ _quoted_ _ piped"], "album files      \(names)")

        report(AlbumNames.albumTitle("Album - Homework (25th Anniversary Edition)") == "Homework (25th Anniversary Edition)" && AlbumNames.year([1996, nil, 1996, 2022]) == 1996,
               "album names      title without its prefix, the year of most songs")

        let candidates = [
            AlbumNames.Candidate(title: "Daft Punk - Revolution 909 (Official Music Video Remastered)", channel: "Daft Punk", duration: 235, link: "video"),
            AlbumNames.Candidate(title: "Daft Punk - Revolution 909 (Official Audio)", channel: "Daft Punk", duration: 335, link: "audio"),
            AlbumNames.Candidate(title: "Daft Punk \u{2014} Revolution 909 (Extended)", channel: "Endless Stream", duration: 337, link: "extended"),
            AlbumNames.Candidate(title: "Revolution 909 (Live)", channel: "Someone", duration: 334, link: "live"),
        ]
        let picked = AlbumNames.pick(candidates, title: "Revolution 909", artist: "Daft Punk", duration: 335.026)
        let none = AlbumNames.pick(candidates, title: "Revolution 909", artist: "Daft Punk", duration: 600)
        report(picked?.link == "audio" && none == nil, "album search     \(picked?.link ?? "none"), nothing at 10:00")

        let entries = [("Daftendirekt", 165.0), ("WDPK 83.7 FM", 29), ("Revolution 909", 336), ("Da Funk", 329)].enumerated().map {
            AlbumNames.Candidate(title: $1.0, channel: "Daft Punk", duration: $1.1, link: "e\($0)")
        }
        let songs: [(title: String, duration: Double?)] = [("Daftendirekt", 164.56), ("WDPK 83.7 FM", 28.3), ("Revolution 909", 335.0), ("Da Funk", 328.7), ("Phoenix", 297)]
        let matched = AlbumNames.matchAlbum(songs, to: entries)
        let other = AlbumNames.matchAlbum(songs, to: [AlbumNames.Candidate(title: "Something Else", channel: nil, duration: 200, link: "x")])
        report(matched?.count == 4 && matched?[3]?.link == "e3" && matched?[4] == nil && other == nil,
               "album match      \(matched?.count ?? 0) of 5 songs on the album, none on another")

        let library = AlbumNames.Known([("Sâc! (feat. Spike)", "Guess Who"), ("Da Funk", nil)])
        report(AlbumNames.sameSong(("Sâc! (feat. Spike)", "Guess Who"), ("Sac!", "Guess Who, Spike")) && !AlbumNames.sameSong(("Sâc!", "Guess Who"), ("Sâc!", "Spike"))
            && library.contains(("Sac!", "Guess Who, Spike")) && !library.contains(("Sâc!", "Spike")) && library.contains(("Da Funk", "Daft Punk"))
            && !library.contains(("Phoenix", nil)),
               "album library    the same song by title and first artist")

        report(AlbumNames.largeSpotifyCover("https://i.scdn.co/image/ab67616d00001e028ac778cc7d88779f74d33311") == "https://i.scdn.co/image/ab67616d0000b2738ac778cc7d88779f74d33311",
               "album cover      Spotify's 640 pixel cover")

        // A 16:9 thumbnail turns into its middle square, at most 800 pixels.
        let wide = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        wide.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        wide.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let png = NSMutableData()
        let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, wide.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        let jpeg = AlbumNames.coverJPEG(png as Data)
        let size = jpeg.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map { ($0.width, $0.height) }
        report(size.map { $0 == (800, 800) } ?? false && (jpeg?.count ?? .max) < 200_000,
               "album cover      1920x1080 to \(size.map { "\($0.0)x\($0.1)" } ?? "nothing"), \(jpeg?.count ?? 0) bytes")

        let plan = AlbumReader.plan(youtube: Data(Samples.album.utf8), kind: .youtubeMusicAlbum)
        report(plan?.title == "Homework" && plan?.artist == "Daft Punk" && plan?.songs.count == 2 && plan?.songs[1].tags.track == 2
            && plan?.songs[1].tags.tracks == 2 && plan?.covers.first?.contains("sddefault") == true && plan?.covers.last?.contains("/vi/zrtHaaVpRl8/") == true,
            "album plan       \(plan.map { "\($0.artist) / \($0.title): \($0.songs.map(\.tags.title)), \($0.covers.count) covers" } ?? "nothing")")
    }

    private enum Samples {
        static let album = #"""
        {"_type":"playlist","id":"OLAK5uy_mfg6NA2Q6rWf2THgxCy4kLKAu7gSy0OrA","title":"Album - Homework","uploader":null,"channel":null,
         "thumbnails":[{"url":"https://i9.ytimg.com/s_p/OLAK5uy_mfg6NA2Q6rWf2THgxCy4kLKAu7gSy0OrA/mqdefault.jpg","width":180,"height":180},
                       {"url":"https://i9.ytimg.com/s_p/OLAK5uy_mfg6NA2Q6rWf2THgxCy4kLKAu7gSy0OrA/sddefault.jpg","width":640,"height":640}],
         "entries":[
          {"_type":"url","id":"zrtHaaVpRl8","url":"https://music.youtube.com/watch?v=zrtHaaVpRl8","title":"Daftendirekt","duration":165,"uploader":"Daft Punk"},
          {"_type":"url","id":"Pr1Eo2Ku_KQ","url":"https://music.youtube.com/watch?v=Pr1Eo2Ku_KQ","title":"WDPK 83.7 FM","duration":29,"uploader":"Daft Punk"}]}
        """#
    }

    /// `--add-album <link> --add-album-to <folder>`: adds the album of a link into `folder` the way `muskey --add -o`
    /// does, checked only against the songs already in that folder, prints each step as the tool shows it and what it
    /// wrote, and quits without starting the app.
    static func add(_ link: String, into folder: String) -> Never {
        Task { @MainActor in
            let adder = AlbumAdder.shared
            var lastLine = ""
            adder.onChange = { job in
                let s = job.status
                let line = CLIService.response(job).step ?? ""
                guard line != lastLine else { return }
                lastLine = line
                print(String(format: "%@  %3.0f%%", line, (s.progress ?? 0) * 100))
            }
            let started = Date()
            let job = adder.add(link, into: URL(fileURLWithPath: folder, isDirectory: true))
            while !job.status.done { try? await Task.sleep(for: .milliseconds(300)) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: (try? encoder.encode(job.status)) ?? Data(), as: UTF8.self))
            print(String(format: "done in %.1f s", Date().timeIntervalSince(started)))
            if let album = job.folder {
                let files = (try? FileManager.default.contentsOfDirectory(at: album, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    print(String(format: "%@  %.1f MB", file.path, Double(size) / 1_000_000))
                }
            }
            exit(job.status.error == nil ? 0 : 1)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(3600))
        exit(2)
    }
}
