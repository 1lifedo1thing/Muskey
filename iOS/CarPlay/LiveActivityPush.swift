import Foundation

/// Sends the lyrics Live Activity's updates as ActivityKit pushes through a push relay. iOS drops most updates that an
/// app makes from the background, so the CarPlay Dashboard only follows the song when each line also arrives as a
/// push. The relay holds the team's APNs key and signs the push; the app only holds a credential that the relay
/// accepts for Muskey's Live Activity topic.
struct LiveActivityPush: Sendable {
    let url: URL
    let credential: String
    /// "sandbox" for development builds and the simulator, "production" for TestFlight, the App Store and a profile
    /// that asks for it.
    let environment: String

    static let topic = "com.lowtechguys.Muskey.push-type.liveactivity"

    enum Event: String { case update, end }

    /// The relay's address and credential, copied into the app at build time from a gitignored file
    /// (`Scripts/push-relay.sh`). A build without them updates the activity only from the app.
    static func bundled(_ bundle: Bundle = .main) -> LiveActivityPush? {
        guard let file = bundle.url(forResource: "PushRelay", withExtension: "json") else { return nil }
        return load(file, environment: apnsEnvironment(bundle))
    }

    static func load(_ file: URL, environment: String) -> LiveActivityPush? {
        struct Config: Decodable {
            let url: String
            let credential: String
        }
        guard let data = try? Data(contentsOf: file), let config = try? JSONDecoder().decode(Config.self, from: data),
              let url = URL(string: config.url), url.scheme == "https", !config.credential.isEmpty
        else { return nil }
        return LiveActivityPush(url: url, credential: config.credential, environment: environment)
    }

    static func apnsEnvironment(_ bundle: Bundle = .main) -> String {
        #if targetEnvironment(simulator)
            return "sandbox"
        #else
            let profile = bundle.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
            return environment(profile: profile)
        #endif
    }

    /// The App Store and TestFlight strip `embedded.mobileprovision` from the app and sign it for production pushes, so
    /// an app without one uses production. Development and ad hoc builds carry their profile, which names the
    /// environment.
    static func environment(profile: Data?) -> String {
        guard let profile else { return "production" }
        return environment(inProfile: profile)
    }

    /// The `aps-environment` of a provisioning profile, which is a signed message with its plist in clear text.
    static func environment(inProfile data: Data) -> String {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound ..< data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound ..< end.upperBound], format: nil),
              let entitlements = (plist as? [String: Any])?["Entitlements"] as? [String: Any],
              entitlements["aps-environment"] as? String == "production"
        else { return "sandbox" }
        return "production"
    }

    /// The relay's request: the token and topic that APNs needs, and the ActivityKit payload. APNs keeps the push
    /// with the newest `timestamp`, so a late push never takes a line back.
    static func body(state: LiveLyricsAttributes.ContentState, token: String, environment: String, event: Event,
                     at date: Date) throws -> Data
    {
        let content = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state))
        let seconds = Int(date.timeIntervalSince1970)
        var aps: [String: Any] = ["timestamp": seconds, "event": event.rawValue, "content-state": content]
        if event == .end { aps["dismissal-date"] = seconds }
        let push: [String: Any] = ["env": environment, "token": token, "topic": topic, "pushType": "liveactivity",
                                   "priority": 10, "payload": ["aps": aps]]
        return try JSONSerialization.data(withJSONObject: push, options: [.sortedKeys])
    }

    /// Sends one push. The status is APNs's answer as the relay passes it back, or the relay's own status when it
    /// refused the push (401 credential, 403 topic, 429 rate), or 0 when the relay couldn't be reached.
    func send(_ body: Data, session: URLSession = .shared) async -> (status: Int, reason: String?) {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (status, String(data: data.prefix(120), encoding: .utf8))
            }
            return (reply["status"] as? Int ?? 0, reply["reason"] as? String)
        } catch {
            return (0, error.localizedDescription)
        }
    }
}

extension Data {
    /// A push token as APNs takes it.
    var hexToken: String { map { String(format: "%02x", $0) }.joined() }
}
