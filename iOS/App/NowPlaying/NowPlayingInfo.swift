import Foundation
import MediaPlayer

/// The texts and the info dictionary that the system's Now Playing shows: the Lock Screen, Control Center and
/// CarPlay's Now Playing screen.
enum NowPlayingText {
    /// The album line. While a key shift is set it carries the shift and the key it lands on ("+2 · E major"), since
    /// CarPlay's Now Playing has no other place for it; the album name comes back at 0.
    static func albumLine(album: String, semitones: Int, shiftedKey: MusicKey?) -> String {
        guard semitones != 0 else { return album }
        let shift = FifthsRing.label(ofShift: semitones)
        guard let key = shiftedKey else { return shift }
        return "\(shift) · \(key.longName)"
    }

    @MainActor
    static func albumLine(_ player: Player) -> String {
        albumLine(album: player.song?.album ?? "", semitones: player.semitones, shiftedKey: player.shiftedKey)
    }

    /// What MPNowPlayingInfoCenter gets, without the artwork. The rate is the tempo while playing, so the system's
    /// clock moves at the speed the song is heard.
    static func info(title: String, artist: String, albumLine: String, duration: TimeInterval, elapsed: TimeInterval,
                     playing: Bool, speed: Double) -> [String: Any] {
        [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyAlbumTitle: albumLine,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            // 0.0 and not 0: in an Any literal each branch is boxed on its own, and a bare 0 would be stored as an Int.
            MPNowPlayingInfoPropertyPlaybackRate: playing ? speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
    }

    @MainActor
    static func info(_ player: Player) -> [String: Any]? {
        guard let song = player.song else { return nil }
        return info(title: song.title, artist: song.artist, albumLine: albumLine(player), duration: player.duration,
                    elapsed: player.time, playing: player.isPlaying, speed: player.speed)
    }
}
