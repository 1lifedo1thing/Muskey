import Foundation

/// For `--selftest` and `--links-selftest`: the details of links read from samples of what yt-dlp and Spotify's embed
/// page give, cut down to the fields that Muskey reads, so the test needs no network.
enum LinkDetailsSelfTest {
    static func run() -> Int32 {
        var failed = 0
        run { ok, line in
            print("\(ok ? "ok  " : "FAIL") \(line)")
            if !ok { failed += 1 }
        }
        AlbumAddSelfTest.run { ok, line in
            print("\(ok ? "ok  " : "FAIL") \(line)")
            if !ok { failed += 1 }
        }
        return failed == 0 ? 0 : 1
    }

    /// `--link-details <link>` reads a link on the network as `/api/link` does, prints the answer and quits, without
    /// starting the app.
    static func read(_ link: String) -> Never {
        Task { @MainActor in
            let started = Date()
            let answer = await LinkReader.shared.details(for: link)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: (try? encoder.encode(answer)) ?? Data(), as: UTF8.self))
            print(String(format: "read in %.1fs", Date().timeIntervalSince(started)))
            exit(answer.details == nil ? 1 : 0)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(90))
        exit(2)
    }

    static func run(report: (Bool, String) -> Void) {
        let video = LinkParse.ytdlp(Data(Samples.video.utf8), link: "https://youtu.be/dQw4w9WgXcQ")
        report(video == LinkDetails(kind: .song, site: "YouTube", title: "Never Gonna Give You Up", artist: "Rick Astley", duration: 213,
                                    cover: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hq720.jpg", link: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
               "link video       \(describe(video))")

        let playlist = LinkParse.ytdlp(Data(Samples.playlist.utf8), link: "https://www.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI")
        let songs = playlist?.entries ?? []
        report(playlist?.kind == .list && playlist?.title == "Popular Music Videos" && playlist?.artist == "Music" && playlist?.count == 182
            && songs.count == 2 && playlist?.cover == "https://i.ytimg.com/vi/fOT0BUpITw8/hqdefault.jpg?w=336",
            "link playlist    \(describe(playlist))")
        // `Title - Artist` on the artist's channel, and `Artist - Title ( Video Lyric )`.
        report(songs.first?.title == "BELLAKEO" && songs.first?.artist == "Peso Pluma, Anitta" && songs.first?.duration == 235
            && songs.first?.link == "https://www.youtube.com/watch?v=fOT0BUpITw8" && songs.last?.title == "FN8" && songs.last?.artist == "Arcángel",
            "link entries     \(songs.map { "\($0.artist ?? "") / \($0.title)" })")

        let album = LinkParse.ytdlp(Data(Samples.musicAlbum.utf8), link: "https://music.youtube.com/browse/MPREb_K8qWMWVqXGi")
        report(album?.site == "YouTube Music" && album?.title == "Random Access Memories" && album?.artist == "Daft Punk" && album?.count == 13
            && album?.cover == "https://i9.ytimg.com/s_p/OLAK5uy_kNhM2yaBTOVwrcZJepB1C9P3-n5_Sfy5c/sddefault.jpg",
            "link music album \(describe(album))")

        let track = LinkParse.spotify(LinkParse.nextData(Samples.page(Samples.spotifyTrack)) ?? Data())
        report(track == LinkDetails(kind: .song, site: "Spotify", title: "Never Gonna Give You Up", artist: "Rick Astley", duration: 213.56,
                                    cover: "https://image-cdn-fa.spotifycdn.com/image/ab67616d00001e02baf89eb11ec7c657805d2da0",
                                    link: "https://www.youtube.com/results?search_query=Rick%20Astley%20Never%20Gonna%20Give%20You%20Up",
                                    uri: "spotify:track:4cOdK2wGLETKBW3PvgPWqT"),
               "spotify track    \(describe(track))")

        let list = LinkParse.spotify(LinkParse.nextData(Samples.page(Samples.spotifyPlaylist)) ?? Data())
        let tracks = list?.entries ?? []
        report(list?.kind == .list && list?.title == "Today’s Top Hits" && list?.artist == "Spotify" && tracks.count == 2
            && tracks[0].link == "https://www.youtube.com/results?search_query=Bad%20Bunny%20DtMF" && tracks[0].cover == nil
            && tracks[1].artist == "Justice, Tame Impala, SZA" && tracks[1].duration == 224.877
            // The feature leaves the search, and the first artist stays.
            && tracks[1].link.hasPrefix("https://www.youtube.com/results?search_query=Justice%20Flower%20In%20A%20Hurricane")
            && !tracks[1].link.contains("feat")
            && list?.uri == "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M",
            "spotify playlist \(describe(list)), \(tracks.map(\.link))")

        let albumTracks = LinkParse.spotify(LinkParse.nextData(Samples.page(Samples.spotifyAlbum)) ?? Data())?.entries ?? []
        report(albumTracks.count == 2 && albumTracks.allSatisfy { $0.cover == "https://image-cdn-fa.spotifycdn.com/image/ab67616d00001e029b9b36b0e22870b9f542d937" },
               "spotify album    songs with the album's cover")

        let missing = LinkParse.spotify(LinkParse.nextData(Samples.page(#"{"props":{"pageProps":{"state":null}}}"#)) ?? Data())
        report(missing == nil && LinkParse.nextData("<html></html>") == nil, "spotify missing  a page without an item reads as nothing")

        let sites = ["https://youtu.be/x", "youtu.be/x?si=y", "https://music.youtube.com/watch?v=x", "spotify:track:x", "https://artist.bandcamp.com/track/x",
                     "https://www.example.com/song"].map(LinkParse.siteName)
        report(sites == ["YouTube", "YouTube", "YouTube Music", "Spotify", "Bandcamp", "example.com"], "link sites       \(sites)")

        let mix = LinkParse.ytdlpArguments("https://www.youtube.com/watch?v=abc&list=RDabc")
        let list2 = LinkParse.ytdlpArguments("https://www.youtube.com/watch?v=abc&list=PLx")
        report(mix.contains("--no-playlist") && !list2.contains("--no-playlist") && mix.suffix(2) == ["--", "https://www.youtube.com/watch?v=abc&list=RDabc"],
               "link arguments   a Mix reads as its video, a playlist as a list")
    }

    private static func describe(_ details: LinkDetails?) -> String {
        guard let details else { return "nothing" }
        return "\(details.kind.rawValue) \(details.site): \(details.artist ?? "") / \(details.title), \(details.entries?.count ?? 0) songs, cover \(details.cover ?? "none")"
    }

    /// Samples of real answers, with the thumbnails cut down to a few of each.
    private enum Samples {
        static func page(_ json: String) -> String {
            #"<html><body><script id="__NEXT_DATA__" type="application/json">"# + json + "</script></body></html>"
        }

        static let video = #"""
        {"_type":"video","id":"dQw4w9WgXcQ","title":"Rick Astley - Never Gonna Give You Up (Official Video) (4K Remaster)","track":null,
         "artist":null,"uploader":"Rick Astley","channel":"Rick Astley","duration":213,
         "thumbnail":"https://i.ytimg.com/vi_webp/dQw4w9WgXcQ/maxresdefault.webp",
         "thumbnails":[{"url":"https://i.ytimg.com/vi/dQw4w9WgXcQ/hq720.jpg","width":1280,"height":720},
                       {"url":"https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg","width":1280,"height":720},
                       {"url":"https://i.ytimg.com/vi_webp/dQw4w9WgXcQ/maxresdefault.webp","width":1920,"height":1080}],
         "webpage_url":"https://www.youtube.com/watch?v=dQw4w9WgXcQ","extractor_key":"Youtube"}
        """#

        static let playlist = #"""
        {"_type":"playlist","id":"PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI","title":"Popular Music Videos","uploader":"Music","channel":"Music",
         "playlist_count":182,
         "thumbnails":[{"url":"https://i.ytimg.com/vi/fOT0BUpITw8/hqdefault.jpg?w=168","width":168,"height":94},
                       {"url":"https://i.ytimg.com/vi/fOT0BUpITw8/hqdefault.jpg?w=336","width":336,"height":188}],
         "webpage_url":"https://www.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI","extractor_key":"YoutubeTab",
         "entries":[
          {"_type":"url","ie_key":"Youtube","id":"fOT0BUpITw8","url":"https://www.youtube.com/watch?v=fOT0BUpITw8",
           "title":"BELLAKEO (Video Oficial) - Peso Pluma, Anitta","duration":235,"channel":"Peso Pluma","uploader":"Peso Pluma",
           "thumbnails":[{"url":"https://i.ytimg.com/vi/fOT0BUpITw8/hqdefault.jpg?w=336","width":336,"height":188}]},
          {"_type":"url","ie_key":"Youtube","id":"NFvDHYMzj9U","url":"https://www.youtube.com/watch?v=NFvDHYMzj9U",
           "title":"Arcángel - FN8 ( Video Lyric )","duration":650,"channel":"Arcangel","uploader":"Arcangel",
           "thumbnails":[{"url":"https://i.ytimg.com/vi/NFvDHYMzj9U/hqdefault.jpg?w=336","width":336,"height":188}]},
          {"_type":"url","ie_key":"Youtube","id":"x","url":"https://www.youtube.com/watch?v=x","title":"[Private video]","duration":null}]}
        """#

        static let musicAlbum = #"""
        {"_type":"playlist","id":"OLAK5uy_kNhM2yaBTOVwrcZJepB1C9P3-n5_Sfy5c","title":"Album - Random Access Memories","uploader":null,
         "channel":null,"playlist_count":13,
         "thumbnails":[{"url":"https://i9.ytimg.com/s_p/OLAK5uy_kNhM2yaBTOVwrcZJepB1C9P3-n5_Sfy5c/mqdefault.jpg","width":180,"height":180},
                       {"url":"https://i9.ytimg.com/s_p/OLAK5uy_kNhM2yaBTOVwrcZJepB1C9P3-n5_Sfy5c/sddefault.jpg","width":640,"height":640},
                       {"url":"https://i9.ytimg.com/s_p/OLAK5uy_kNhM2yaBTOVwrcZJepB1C9P3-n5_Sfy5c/maxresdefault.jpg","width":1200,"height":1200}],
         "webpage_url":"https://www.youtube.com/playlist?list=OLAK5uy_kNhM2yaBTOVwrcZJepB1C9P3-n5_Sfy5c","extractor_key":"YoutubeTab",
         "entries":[
          {"_type":"url","ie_key":"Youtube","id":"zKSsP2084nU","url":"https://music.youtube.com/watch?v=zKSsP2084nU","title":"Give Life Back to Music",
           "duration":276,"channel":"Daft Punk","uploader":"Daft Punk"},
          {"_type":"url","ie_key":"Youtube","id":"_vOcbrUsmjM","url":"https://music.youtube.com/watch?v=_vOcbrUsmjM","title":"The Game of Love",
           "duration":323,"channel":"Daft Punk","uploader":"Daft Punk"}]}
        """#

        static let spotifyTrack = #"""
        {"props":{"pageProps":{"state":{"data":{"entity":{"type":"track","name":"Never Gonna Give You Up","title":"Never Gonna Give You Up",
         "uri":"spotify:track:4cOdK2wGLETKBW3PvgPWqT","artists":[{"name":"Rick Astley","uri":"spotify:artist:0gxyHStUsqpMadRV0Di1Qt"}],
         "duration":213560,"visualIdentity":{"image":[
          {"url":"https://image-cdn-fa.spotifycdn.com/image/ab67616d00001e02baf89eb11ec7c657805d2da0","maxHeight":300,"maxWidth":300},
          {"url":"https://image-cdn-fa.spotifycdn.com/image/ab67616d00004851baf89eb11ec7c657805d2da0","maxHeight":64,"maxWidth":64},
          {"url":"https://image-cdn-fa.spotifycdn.com/image/ab67616d0000b273baf89eb11ec7c657805d2da0","maxHeight":640,"maxWidth":640}]}}}}}}}
        """#

        static let spotifyAlbum = #"""
        {"props":{"pageProps":{"state":{"data":{"entity":{"type":"album","name":"Random Access Memories","title":"Random Access Memories",
         "subtitle":"Daft Punk","uri":"spotify:album:4m2880jivSbbyEGAKfITCa","artists":null,"duration":0,"visualIdentity":{"image":[
          {"url":"https://image-cdn-fa.spotifycdn.com/image/ab67616d00001e029b9b36b0e22870b9f542d937","maxHeight":300,"maxWidth":300},
          {"url":"https://image-cdn-fa.spotifycdn.com/image/ab67616d000048519b9b36b0e22870b9f542d937","maxHeight":64,"maxWidth":64}]},
         "trackList":[
          {"uri":"spotify:track:0dEIca2nhcxDUV8C5QkPYb","title":"Give Life Back to Music","subtitle":"Daft Punk","duration":275386,"isPlayable":true},
          {"uri":"spotify:track:3ctALmweZBapfBdFiIVpji","title":"The Game of Love","subtitle":"Daft Punk","duration":322146,"isPlayable":true}]}}}}}}
        """#

        static let spotifyPlaylist = #"""
        {"props":{"pageProps":{"state":{"data":{"entity":{"type":"playlist","name":"Today’s Top Hits","title":"Today’s Top Hits",
         "subtitle":"Spotify","uri":"spotify:playlist:37i9dQZF1DXcBWIGoYBM5M","duration":0,"visualIdentity":{"image":[
          {"url":"https://image-cdn-fa.spotifycdn.com/image/ab67706f00000001ae9e9a623f64b07a8e706e68","maxHeight":64,"maxWidth":64},
          {"url":"https://image-cdn-fa.spotifycdn.com/image/ab67706f00000002ae9e9a623f64b07a8e706e68","maxHeight":300,"maxWidth":300}]},
         "trackList":[
          {"uri":"spotify:track:3sK8wGT43QFpWrvNQsrQya","title":"DtMF","subtitle":"Bad Bunny","duration":237117,"isPlayable":true},
          {"uri":"spotify:track:4HCOHRCSQelz2GPX8iTamO",
           "title":"Flower In A Hurricane (feat. Tame Impala, SZA, King Gizzard & the Lizard Wizard) [From GTAVI: Original Score]",
           "subtitle":"Justice,\u00a0Tame Impala,\u00a0SZA","duration":224877,"isPlayable":true}]}}}}}}
        """#
    }
}
