import Foundation

/// A musical key: a tonic pitch class (0 = C) and a mode.
struct MusicKey: Hashable, Codable, Sendable {
    var tonic: Int
    var minor: Bool

    private static let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    private static let flatNames = ["C", "D♭", "D", "E♭", "E", "F", "G♭", "G", "A♭", "A", "B♭", "B"]

    /// Parses Muskey's key strings: "E", "F#m", "Bbm", "E♭ minor", "A major".
    init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespaces)
        guard let first = s.first, let base = "CDEFGAB".firstIndex(of: first.uppercased().first!) else { return nil }
        let semis = [0, 2, 4, 5, 7, 9, 11][ "CDEFGAB".distance(from: "CDEFGAB".startIndex, to: base)]
        s.removeFirst()
        var tonic = semis
        if s.hasPrefix("#") || s.hasPrefix("♯") { tonic += 1; s.removeFirst() }
        else if s.hasPrefix("b") || s.hasPrefix("♭") { tonic -= 1; s.removeFirst() }
        let rest = s.trimmingCharacters(in: .whitespaces).lowercased()
        let minor = rest.hasPrefix("m") && !rest.hasPrefix("maj")
        self.tonic = (tonic + 12) % 12
        self.minor = minor
    }

    init(tonic: Int, minor: Bool) {
        self.tonic = ((tonic % 12) + 12) % 12
        self.minor = minor
    }

    func transposed(_ semitones: Int) -> MusicKey { MusicKey(tonic: tonic + semitones, minor: minor) }

    /// The relative major or minor.
    var relative: MusicKey { minor ? MusicKey(tonic: tonic + 3, minor: false) : MusicKey(tonic: tonic - 3, minor: true) }

    /// The shift from this key to `target`, from −6 to +5 semitones, as the Mac's Keep Key moves a song: to the target
    /// itself in the same mode, or to its relative key in the other mode, so A major goes to E♭ major for C minor.
    func shift(to target: MusicKey) -> Int {
        let goal = target.minor == minor ? target : target.relative
        return ((goal.tonic - tonic + 6) % 12 + 12) % 12 - 6
    }

    /// Short name: "E", "F#m", "B♭". Flats for the keys whose signature has flats, as the Mac's notation spells them.
    var shortName: String {
        let useFlats = minor ? [2, 7, 0, 5, 10].contains(tonic) : [5, 10, 3, 8, 1].contains(tonic)
        let name = (useFlats ? Self.flatNames : Self.sharpNames)[tonic]
        return minor ? name + "m" : name
    }

    /// Tonic names as the HUD, the web remote and the ring spell them: flats for the major keys that have them, C♯ and
    /// G♯ for the minor keys, so a key reads the way a chord chart writes it.
    static let majorTonics = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    static let minorTonics = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "G♯", "A", "B♭", "B"]

    /// The tonic as the screen writes it: "E♭", "C♯".
    var tonicName: String { (minor ? Self.minorTonics : Self.majorTonics)[tonic] }

    /// Long name for CarPlay's album line and VoiceOver: "E major", "E♭ minor".
    var longName: String { "\(tonicName) \(minor ? "minor" : "major")" }
}

/// Geometry of Muskey's circle of fifths ring (the Mac's `FifthsRing`, the web remote's `.wheel`).
/// Slot 0 sits at the top and holds the original key; slots go clockwise, each a fifth higher.
enum FifthsRing {
    static let slots = 12

    /// Key shift in semitones, from −6 to +5, of a slot clockwise from the top.
    static func shift(ofSlot slot: Int) -> Int {
        let s = ((slot * 7) % 12 + 12) % 12
        return s > 5 ? s - 12 : s
    }

    /// Slot that holds a key shift.
    static func slot(ofShift shift: Int) -> Int {
        (0 ..< slots).first { self.shift(ofSlot: $0) == normalized(shift) } ?? 0
    }

    /// Shift folded into −6…+5.
    static func normalized(_ shift: Int) -> Int {
        let s = ((shift % 12) + 12) % 12
        return s > 5 ? s - 12 : s
    }

    enum Tint { case selected, fourthOrFifth, wholeStep, plain }

    /// Colouring of a slot relative to the selected shift, as in the app: honey for the selected key, red a fourth or
    /// fifth from it, sage a whole step from it.
    static func tint(ofShift shift: Int, selected: Int) -> Tint {
        let d = normalized(shift - selected)
        if d == 0 { return .selected }
        if abs(d) == 5 { return .fourthOrFifth }
        if abs(d) == 2 { return .wholeStep }
        return .plain
    }

    /// Text on a slot: "0", "+2", "−5".
    static func label(ofShift shift: Int) -> String {
        shift == 0 ? "0" : shift > 0 ? "+\(shift)" : "−\(-shift)"
    }
}
