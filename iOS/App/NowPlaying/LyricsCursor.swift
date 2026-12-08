import Foundation

/// Where the song is in its lyrics: the line being sung and the next one with words. Timed lyrics mark instrumental
/// breaks with empty lines, so a break has no current line, and the next line skips the empty ones.
struct LyricsCursor: Equatable {
    /// Index in all lines of the line that started last, nil before the first line.
    var lineIndex: Int?
    /// Words of the line being sung, nil before the first line and during a break.
    var current: String?
    /// The next line that has words.
    var next: String?
    /// The two lines with words after `next`, for the Live Activity in the car, which shows what comes up.
    var later: [String] = []

    init(lines: [LyricLine], time: TimeInterval) {
        lineIndex = lines.lastIndex { $0.time <= time }
        current = lineIndex.flatMap { Self.words(lines[$0].text) }
        let start = lineIndex.map { $0 + 1 } ?? 0
        let coming = start < lines.count ? Array(lines[start...].lazy.compactMap { Self.words($0.text) }.prefix(3)) : []
        next = coming.first
        later = Array(coming.dropFirst())
    }

    init(lineIndex: Int?, current: String?, next: String?, later: [String] = []) {
        self.lineIndex = lineIndex
        self.current = current
        self.next = next
        self.later = later
    }

    static let none = LyricsCursor(lineIndex: nil, current: nil, next: nil)

    static func words(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension LyricsState {
    /// Lines of ready lyrics, empty otherwise.
    var lines: [LyricLine] {
        if case let .ready(lines, _, _) = self { return lines }
        return []
    }
}

@MainActor
extension AppModel {
    var lyricsCursor: LyricsCursor { LyricsCursor(lines: lyrics.lines, time: player.time) }
}
