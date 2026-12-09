import Foundation

// Compiled into the app and into its share extension (MuskeyShare), which finds the link in what another app shares
// and hands it to the app. It stays small, since a share extension has little memory.

/// Finds a link in the search bar's text, also with words or spaces around it, as a link shared from another app
/// often comes with its title.
enum LinkFinder {
    static func find(in text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 4 else { return nil }
        // A Spotify URI, as Spotify's Copy Song URI gives it.
        if let range = text.range(of: #"spotify:(track|album|playlist|artist):[A-Za-z0-9]+"#, options: .regularExpression) {
            let parts = text[range].split(separator: ":")
            return URL(string: "https://open.spotify.com/\(parts[1])/\(parts[2])")
        }
        guard text.contains("."), let detector else { return nil }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host(), host.contains(".") else { continue }
            let written = (text as NSString).substring(with: match.range)
            if written.lowercased().hasPrefix("http://") || written.lowercased().hasPrefix("https://") { return url }
            // Without its scheme, a link counts only with a path, like `youtu.be/…`: a title with a dot in it, like
            // `Radio.fm`, would read as a link too.
            guard url.path().count > 1, let secure = URL(string: "https://" + written) else { continue }
            return secure
        }
        return nil
    }

    /// Matching doesn't change the detector, which is safe to share.
    nonisolated(unsafe) private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// A Spotify link downloads only from the YouTube search that is found for it, so it waits until it is read.
    static func isSpotify(_ url: URL) -> Bool {
        url.host()?.lowercased().hasSuffix("spotify.com") == true
    }
}

/// A link from the Share sheet of another app, on its way to the songs face. The extension keeps it in the App Group
/// and opens `muskey://link?url=…`; when iOS doesn't open the app, the app finds the link there the next time it
/// comes to the front.
enum ShareInbox {
    static let group = "group.com.lowtechguys.Muskey"
    static let defaults = UserDefaults(suiteName: group)
    private static let key = "sharedLink"
    /// A link that waited longer than this was shared too long ago to show up in the search bar.
    static let lifetime: TimeInterval = 24 * 3600

    static func put(_ link: URL, in defaults: UserDefaults? = defaults, at date: Date = Date()) {
        defaults?.set(["url": link.absoluteString, "date": date.timeIntervalSince1970], forKey: key)
    }

    /// The link that waits, which is taken out of the inbox. Nil when none waits or it waited too long.
    static func take(from defaults: UserDefaults? = defaults, now: Date = Date()) -> URL? {
        guard let defaults, let entry = defaults.dictionary(forKey: key) else { return nil }
        defaults.removeObject(forKey: key)
        guard let text = entry["url"] as? String, let date = entry["date"] as? Double,
              now.timeIntervalSince1970 - date < lifetime else { return nil }
        return URL(string: text)
    }

    /// Forgets the link that waits once the app showed the newest one from `muskey://link`.
    static func clear(in defaults: UserDefaults? = defaults) {
        defaults?.removeObject(forKey: key)
    }

    /// `muskey://link?url=<the link>`, with every character of the link that a query could split on percent-encoded.
    static func appURL(for link: URL) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = link.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return URL(string: "muskey://link?url=\(encoded)")!
    }

    /// The web or Spotify link of `muskey://link?url=…`, and nil for any other address.
    static func link(from url: URL) -> URL? {
        guard url.scheme?.lowercased() == "muskey", url.host()?.lowercased() == "link",
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value
        else { return nil }
        return LinkFinder.find(in: value)
    }
}
