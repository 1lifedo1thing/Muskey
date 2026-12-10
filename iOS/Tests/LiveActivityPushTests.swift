@testable import Muskey
import XCTest

final class LiveActivityPushTests: XCTestCase {
    private let state = LiveLyricsAttributes.ContentState(line: "Drifting where the river bends", next: "Every light a little promise",
                                                         shift: "+2", playing: true, title: "Paper Lanterns", artist: "Ada Vale")

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testUpdateBody() throws {
        let at = Date(timeIntervalSince1970: 1_796_721_234.9)
        let body = try json(LiveActivityPush.body(state: state, token: "ab01", environment: "sandbox", event: .update, at: at))
        XCTAssertEqual(body["env"] as? String, "sandbox")
        XCTAssertEqual(body["token"] as? String, "ab01")
        XCTAssertEqual(body["topic"] as? String, "com.lowtechguys.Muskey.push-type.liveactivity")
        XCTAssertEqual(body["pushType"] as? String, "liveactivity")
        XCTAssertEqual(body["priority"] as? Int, 10)
        let aps = try XCTUnwrap((body["payload"] as? [String: Any])?["aps"] as? [String: Any])
        XCTAssertEqual(aps["timestamp"] as? Int, 1_796_721_234)
        XCTAssertEqual(aps["event"] as? String, "update")
        XCTAssertNil(aps["dismissal-date"])
        // ActivityKit decodes the content state with the widget's own Codable, so it must read back as the same state.
        let content = try JSONSerialization.data(withJSONObject: XCTUnwrap(aps["content-state"]))
        XCTAssertEqual(try JSONDecoder().decode(LiveLyricsAttributes.ContentState.self, from: content), state)
    }

    func testEndBodyDismissesAtOnce() throws {
        let at = Date(timeIntervalSince1970: 1_796_721_300)
        let body = try json(LiveActivityPush.body(state: state, token: "ab01", environment: "production", event: .end, at: at))
        let aps = try XCTUnwrap((body["payload"] as? [String: Any])?["aps"] as? [String: Any])
        XCTAssertEqual(aps["event"] as? String, "end")
        XCTAssertEqual(aps["dismissal-date"] as? Int, 1_796_721_300)
        XCTAssertEqual(body["env"] as? String, "production")
    }

    func testEnvironmentFromTheProfile() throws {
        func profile(_ env: String?) throws -> Data {
            var entitlements: [String: Any] = ["application-identifier": "TEAM.com.lowtechguys.Muskey"]
            if let env { entitlements["aps-environment"] = env }
            let plist = try PropertyListSerialization.data(fromPropertyList: ["Entitlements": entitlements], format: .xml, options: 0)
            // The plist sits between the bytes of the signature.
            return Data([0x30, 0x80, 0x06, 0x09]) + plist + Data([0x00, 0xA0, 0x82])
        }
        XCTAssertEqual(LiveActivityPush.environment(inProfile: try profile("production")), "production")
        XCTAssertEqual(LiveActivityPush.environment(inProfile: try profile("development")), "sandbox")
        XCTAssertEqual(LiveActivityPush.environment(inProfile: try profile(nil)), "sandbox")
        XCTAssertEqual(LiveActivityPush.environment(inProfile: Data("not a profile".utf8)), "sandbox")
    }

    /// TestFlight and the App Store install the app without its profile, and those installs take production pushes.
    func testNoProfileMeansProduction() throws {
        XCTAssertEqual(LiveActivityPush.environment(profile: nil), "production")
        let development = try PropertyListSerialization.data(fromPropertyList: ["Entitlements": ["aps-environment": "development"]],
                                                             format: .xml, options: 0)
        XCTAssertEqual(LiveActivityPush.environment(profile: development), "sandbox")
    }

    func testRelayConfig() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("PushRelay-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"url": "https://relay.example.com/v1/push", "credential": "secret"}"#.utf8).write(to: file)
        let push = try XCTUnwrap(LiveActivityPush.load(file, environment: "sandbox"))
        XCTAssertEqual(push.url.absoluteString, "https://relay.example.com/v1/push")
        XCTAssertEqual(push.credential, "secret")

        try Data(#"{"url": "http://relay.example.com/v1/push", "credential": "secret"}"#.utf8).write(to: file)
        XCTAssertNil(LiveActivityPush.load(file, environment: "sandbox"), "a credential never travels in clear text")
        try Data(#"{"url": "https://relay.example.com/v1/push", "credential": ""}"#.utf8).write(to: file)
        XCTAssertNil(LiveActivityPush.load(file, environment: "sandbox"))
        XCTAssertNil(LiveActivityPush.load(file.appendingPathExtension("missing"), environment: "sandbox"))
    }

    func testSendReadsTheRelayAnswer() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RelayStub.self]
        let session = URLSession(configuration: config)
        let push = LiveActivityPush(url: URL(string: "https://relay.example.com/v1/push")!, credential: "secret", environment: "sandbox")
        let body = try LiveActivityPush.body(state: state, token: "ab01", environment: "sandbox", event: .update, at: Date())

        RelayStub.answer = (200, #"{"status": 200, "reason": null}"#)
        var result = await push.send(body, session: session)
        XCTAssertEqual(result.status, 200)
        XCTAssertNil(result.reason)
        XCTAssertEqual(RelayStub.seen?.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        XCTAssertEqual(RelayStub.seen?.httpMethod, "POST")

        RelayStub.answer = (200, #"{"status": 400, "reason": "BadDeviceToken"}"#)
        result = await push.send(body, session: session)
        XCTAssertEqual(result.status, 400)
        XCTAssertEqual(result.reason, "BadDeviceToken")

        RelayStub.answer = (429, "rate limited")
        result = await push.send(body, session: session)
        XCTAssertEqual(result.status, 429)
        XCTAssertEqual(result.reason, "rate limited")
    }

    func testHexToken() {
        XCTAssertEqual(Data([0x00, 0xAB, 0x7F]).hexToken, "00ab7f")
    }
}

/// Answers every request with `answer` and keeps the last request.
private final class RelayStub: URLProtocol {
    nonisolated(unsafe) static var answer: (status: Int, body: String) = (200, "{}")
    nonisolated(unsafe) static var seen: URLRequest?

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.seen = request
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.answer.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
