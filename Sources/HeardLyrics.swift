import Foundation

/// Lyrics written by ear, for a song that no lyrics source has: the phrases that Whisper or Apple's speech model heard
/// in the vocals, as lines that start when they were sung. The Mac writes them for the iPhone app with Whisper, and the
/// iPhone writes them with Apple's speech model when no Mac can.
enum HeardLyrics {
    struct Line: Codable, Equatable, Sendable {
        var time: Double
        var text: String
    }

    /// A pause this long between two words ends a phrase.
    static let phraseGap = 0.7
    /// The longest phrase, as long as the clips of the vocals that Whisper hears.
    static let longestPhrase = 10.0
    /// A line ends after this many words when no word starts with a capital.
    static let longestLine = 12
    /// A pause this long between two phrases leaves an empty line, so no line shows as sung over an instrumental part.
    static let breakGap = 6.0

    /// Words heard in one go, such as Apple's speech model gives them for a whole song, as phrases: a pause between two
    /// words or a phrase that runs too long starts a new one.
    static func phrases(_ words: [LyricsAligner.Heard]) -> [[LyricsAligner.Heard]] {
        var phrases: [[LyricsAligner.Heard]] = []
        var phrase: [LyricsAligner.Heard] = []
        for word in words.sorted(by: { $0.start < $1.start }) where !word.text.trimmingCharacters(in: .whitespaces).isEmpty {
            if let first = phrase.first, let last = phrase.last, word.start - last.end >= phraseGap || word.end - first.start > longestPhrase {
                phrases.append(phrase)
                phrase = []
            }
            phrase.append(word)
        }
        if !phrase.isEmpty { phrases.append(phrase) }
        return phrases
    }

    /// The lines of the phrases, in the order they were sung. Whisper and Apple's speech model start each sung line with
    /// a capital, so a phrase of several lines is split there, and after `longestLine` words.
    static func lines(_ phrases: [[LyricsAligner.Heard]]) -> [Line] {
        var lines: [Line] = []
        var end: Double?
        for phrase in phrases.sorted(by: { ($0.first?.start ?? 0) < ($1.first?.start ?? 0) }) {
            let words = phrase.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            guard let first = words.first, let last = words.last else { continue }
            if let end, first.start - end > breakGap { lines.append(Line(time: end + 1, text: "")) }
            var line: [LyricsAligner.Heard] = []
            func close() {
                guard let start = line.first?.start else { return }
                lines.append(Line(time: start, text: held(line.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))))
                line = []
            }
            for word in words {
                if line.count >= longestLine || (line.count >= 3 && startsLine(word.text)) { close() }
                line.append(word)
            }
            close()
            end = max(end ?? last.end, last.end)
        }
        return lines
    }

    /// Enough was heard to show as lyrics: a few lines of words, not a word or two that the model made out of the
    /// instruments.
    static func sung(_ lines: [Line]) -> Bool {
        let counts = lines.map { $0.text.split(whereSeparator: \.isWhitespace).count }
        return counts.filter { $0 >= 2 }.count >= 3 && counts.reduce(0, +) >= 12
    }

    /// A held note, which Whisper writes as `AHHHHHHHHHHHHHHHH`, with each letter at most three times, so the line fits
    /// on a phone.
    static func held(_ text: String) -> String {
        text.replacingOccurrences(of: #"(\p{L})\1{3,}"#, with: "$1$1$1", options: .regularExpression)
    }

    /// A capital that isn't the word I.
    static func startsLine(_ word: String) -> Bool {
        guard let first = word.first, first.isUppercase else { return false }
        let bare = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return !["i", "i'm", "i'll", "i've", "i'd", "i’m", "i’ll", "i’ve", "i’d"].contains(bare)
    }
}
