import ActivityKit
import Foundation

/// The Live Activity of a recording: the time, the level and a button that pauses or records, on the Lock Screen and
/// in the Dynamic Island. It lasts as long as the recording screen is up. Compiled into the app and the MuskeyLive
/// extension.
struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Recording, or in the pre-roll before it.
        var recording: Bool
        /// Playing the recording back. The time runs as it does while recording.
        var playing: Bool = false
        /// When the current run of the timer started, or when the timer stopped while paused.
        var since: Date
        /// The time shown at `since`: the playhead, in seconds.
        var elapsed: TimeInterval
        var name: String
        /// The key and tempo heard ("A minor · 92 BPM"), empty before they are heard or when the name says the same.
        var details: String
        /// Six bars from 0 to 1, the oldest first: the level over the last second. All 0 while paused.
        var levels: [Double]

        /// The time runs.
        var running: Bool { recording || playing }

        /// The time shown at `date`, in seconds.
        func time(at date: Date) -> TimeInterval {
            running ? elapsed + max(0, date.timeIntervalSince(since)) : elapsed
        }

        /// The range for `Text(timerInterval:pauseTime:)`: it starts when the timer read 0:00.
        var timerRange: ClosedRange<Date> {
            let zero = since.addingTimeInterval(-elapsed)
            return zero ... zero.addingTimeInterval(24 * 3600)
        }

        /// Where the timer stands still: nil while it runs.
        var pauseTime: Date? { running ? nil : since }
    }

    /// The recording's name when the activity started. The content state has the current one.
    var name: String
}
