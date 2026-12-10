import BackgroundTasks
import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "MacLink")

/// The paired Macs and everything the iPhone asks of them, over the HTTP server of the Mac's remote (the server that
/// the web remote uses), with the pairing key in a header.
@MainActor
final class MacLink: MacService {
    static let shared = MacLink()
    nonisolated static let keyHeader = "X-Muskey-Key"
    static let syncTaskID = "com.lowtechguys.Muskey.sync"

    enum Failure: LocalizedError, Equatable {
        case noMac
        case unreachable(String)
        case refused
        case noSyncedFolder
        case notAMacSong
        /// The Mac doesn't list the song anymore: its file was moved, renamed or deleted there.
        case gone
        /// The Mac needs yt-dlp to read a link, which Install yt-dlp in its HUD puts there.
        case needsDownloader
        case mac(String)

        var errorDescription: String? {
            switch self {
            case .noMac: "No Mac is paired"
            case let .unreachable(name): "\(name) can't be reached"
            case .refused: "The pairing code changed on the Mac. Scan it again"
            case .noSyncedFolder: "The Mac has no synced folder"
            case .notAMacSong: "That song isn't on a Mac"
            case .gone: "The Mac doesn't list this song anymore"
            case .needsDownloader: "The Mac needs yt-dlp to read the link"
            case let .mac(text): text
            }
        }
    }

    /// Where a Mac answered last: an address on the same network, or its Tailscale name or address from afar.
    struct Route: Equatable, Sendable {
        var base: URL
        var local: Bool
    }

    private(set) var macs: [MacInfo] = []
    var current: MacInfo? {
        didSet {
            guard oldValue?.id != current?.id else { return }
            defaults.set(current?.id, forKey: "macCurrent")
            onChange?()
            Task { await refreshSongs() }
        }
    }

    var output: MacOutput {
        didSet {
            guard oldValue != output else { return }
            defaults.set(output.rawValue, forKey: "macOutput")
            onChange?()
            AppModel.shared?.macOutputChanged()
        }
    }

    var onChange: (() -> Void)?
    /// The song that plays on the Mac for the iPhone, from the Mac's last answer.
    private(set) var playback: MacPlayback?
    let cache = MacCache()
    /// Names the iPhone's stream to the Mac, so leaving closes only this phone's stream.
    let clientID: String
    /// `--mac-copy-delay=N` holds every copy back for N seconds, for testing the stream before the copy arrives.
    var copyDelay: TimeInterval = 0

    private let defaults = UserDefaults.standard
    let discovery = MacDiscovery()
    /// `--mac-only-names` reaches Macs only by name, which tests the way over Tailscale from the same network.
    private let onlyNames = ProcessInfo.processInfo.arguments.contains("--mac-only-names")
    /// `--mac-no-sync` leaves the Synced folder alone, for a test against a Mac whose folder is large.
    private let noSync = ProcessInfo.processInfo.arguments.contains("--mac-no-sync")
    private let session: URLSession
    private var routes: [String: Route] = [:]
    private var statuses: [String: MacStatus] = [:]
    private var probing: [String: Task<Route?, Never>] = [:]
    /// When each Mac last answered anything, by id.
    private var answered: [String: Date] = [:]
    /// When the last probe of each Mac ended, by id.
    private var probed: [String: Date] = [:]
    private var speeds: TransferSpeeds
    private var listings: [String: MacWire.Library] = [:]
    private var copies: [String: Task<URL, Error>] = [:]
    private var copyProgress: [String: [@Sendable (Double) -> Void]] = [:]
    private var stemCopies: [String: Task<URL?, Never>] = [:]
    /// What each Mac said about its separation speed in its last hello, by the Mac's id.
    private var computes: [String: MacWire.Compute]
    /// The songs that the iPhone sent to a Mac for a separation, as "Mac id|content hash", which the Mac keeps for a week.
    private var sentForStems: [String]
    private var streaming: (mac: MacInfo, song: String?, seen: Bool, ended: Bool)?
    private var poller: Task<Void, Never>?
    private var pendingLive: (key: Int?, speed: Double?) = (nil, nil)
    private var liveTask: Task<Void, Never>?
    private var sentVolumes: [Stem: Float] = [:]
    private var syncTask: Task<Void, Error>?
    private var lastSync: Date?
    private var hasSyncedFolder = false
    private var ticker: Timer?
    private var refreshing: Task<Void, Never>?

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        if let id = UserDefaults.standard.string(forKey: "macClientID") {
            clientID = id
        } else {
            clientID = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16).description
            UserDefaults.standard.set(clientID, forKey: "macClientID")
        }
        output = MacOutput(rawValue: UserDefaults.standard.string(forKey: "macOutput") ?? "") ?? .iPhone
        speeds = (UserDefaults.standard.data(forKey: "macSpeeds")).flatMap { try? JSONDecoder().decode(TransferSpeeds.self, from: $0) } ?? TransferSpeeds()
        computes = (UserDefaults.standard.data(forKey: "macComputes")).flatMap { try? JSONDecoder().decode([String: MacWire.Compute].self, from: $0) } ?? [:]
        sentForStems = UserDefaults.standard.stringArray(forKey: "macSentForStems") ?? []
        hasSyncedFolder = UserDefaults.standard.bool(forKey: "macHasSyncedFolder")
        if let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--mac-copy-delay=") }) {
            copyDelay = Double(arg.dropFirst("--mac-copy-delay=".count)) ?? 0
        }
        loadMacs()
        // A Mac that didn't answer when the app last asked starts as not reachable, so its songs don't wait for it
        // while the first probe of this launch runs.
        let remembered = defaults.dictionary(forKey: "macStatuses") as? [String: String] ?? [:]
        for mac in macs {
            switch remembered[mac.id] {
            case "unreachable": statuses[mac.id] = .unreachable
            case "refused": statuses[mac.id] = .refused
            default: break
            }
        }
        let currentID = defaults.string(forKey: "macCurrent")
        current = macs.first { $0.id == currentID } ?? macs.first
        for mac in macs { listings[mac.id] = Self.loadListing(mac.id) }
        // Bonjour browsing starts once the app is active (becameActive), not during launch or a background refresh, and
        // only with a paired Mac or once Pair a Mac opened.
        discovery.onChange = { [weak self] in self?.probeAll() }
        startSchedules()
        cache.sweep()
    }

    // MARK: Paired Macs

    private struct StoredMac: Codable {
        var id: String
        var name: String
        var addresses: [String]
        var port: Int
        var https: Bool
    }

    private func loadMacs() {
        guard let data = defaults.data(forKey: "macs"), let stored = try? JSONDecoder().decode([StoredMac].self, from: data) else { return }
        macs = stored.compactMap { mac in
            guard let key = MacKeychain.get(mac.id) else { return nil }
            return MacInfo(id: mac.id, name: mac.name, addresses: mac.addresses, port: mac.port, key: key, https: mac.https)
        }
    }

    private func saveMacs() {
        let stored = macs.map { StoredMac(id: $0.id, name: $0.name, addresses: $0.addresses, port: $0.port, https: $0.https) }
        defaults.set(try? JSONEncoder().encode(stored), forKey: "macs")
    }

    func status(of mac: MacInfo) -> MacStatus { statuses[mac.id] ?? .connecting }

    func pair(with url: URL) async throws -> MacInfo {
        var mac = try MacPairing.parse(url)
        switch await Self.probe(candidates(for: mac), key: mac.key, session: session) {
        case let .found(route, hello):
            mac = Self.adopting(hello, into: mac)
            routes[mac.id] = route
            statuses[mac.id] = .connected
            answered[mac.id] = Date()
        case .refused:
            throw Failure.refused
        case .unreachable:
            // A link from a Mac app that names itself pairs now and connects later; an older link has nothing to
            // know the Mac by until it answers.
            guard !mac.id.hasPrefix("link:") else { throw Failure.unreachable(mac.name) }
            statuses[mac.id] = .unreachable
        }
        MacKeychain.set(mac.key, for: mac.id)
        // Pairing again replaces the Mac's old key, and an entry of the same Mac from a link that didn't name it.
        let old = macs.filter { $0.id == mac.id || $0.id.hasPrefix("link:") && !Set($0.addresses).isDisjoint(with: mac.addresses) }
        for stale in old where stale.id != mac.id { MacKeychain.remove(stale.id) }
        let index = macs.firstIndex { old.contains($0) } ?? macs.endIndex
        macs.removeAll { old.contains($0) }
        macs.insert(mac, at: min(index, macs.endIndex))
        saveMacs()
        rememberStatuses()
        browseWhileActive()
        current = mac
        onChange?()
        if !noSync { Task { try? await sync() } }
        return mac
    }

    func forget(_ mac: MacInfo) {
        MacKeychain.remove(mac.id)
        macs.removeAll { $0.id == mac.id }
        routes[mac.id] = nil
        statuses[mac.id] = nil
        answered[mac.id] = nil
        rememberStatuses()
        listings[mac.id] = nil
        try? FileManager.default.removeItem(at: Self.listingURL(mac.id))
        saveMacs()
        if current?.id == mac.id { current = macs.first }
        onChange?()
    }

    // MARK: Reaching a Mac

    private enum Probe: Sendable {
        case found(Route, MacWire.Hello)
        case refused
        case unreachable
    }

    /// The addresses to try, the one that Bonjour found on this network first.
    private func candidates(for mac: MacInfo) -> [Route] {
        var routes: [Route] = []
        if !onlyNames, let found = discovery.found[mac.id], let url = URL(string: "http://\(found.host):\(found.port)") {
            routes.append(Route(base: url, local: true))
        }
        for address in mac.addresses where !onlyNames || MacPairing.isName(address) {
            guard let url = MacPairing.base(address, mac: mac), !routes.contains(where: { $0.base == url }) else { continue }
            routes.append(Route(base: url, local: Self.isLocal(address)))
        }
        return routes
    }

    /// An address of a private network, as opposed to a Tailscale name or address, which can be far away.
    nonisolated static func isLocal(_ address: String) -> Bool {
        let host = address.lowercased()
        if host.hasSuffix(".local") || host == "localhost" { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return host.hasPrefix("fe80:") || host.hasPrefix("fd") }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16 ... 31): return true
        default: return false
        }
    }

    /// The Mac's answer to a request for a host name or address that it doesn't serve on, such as a Tailscale address
    /// while it serves HTTPS only for its Tailscale name. A key it doesn't know gets a 403 with other words.
    nonisolated static func unknownHost(_ body: Data) -> Bool {
        String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "Unknown host"
    }

    /// Asks every address at once and keeps the first one that answers with this key.
    private nonisolated static func probe(_ candidates: [Route], key: String, session: URLSession) async -> Probe {
        guard !candidates.isEmpty else { return .unreachable }
        return await withTaskGroup(of: Probe.self) { group in
            for route in candidates {
                group.addTask {
                    var request = URLRequest(url: route.base.appendingPathComponent("api/hello"))
                    request.setValue(key, forHTTPHeaderField: keyHeader)
                    request.timeoutInterval = route.local ? 3 : 8
                    guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return .unreachable }
                    if http.statusCode == 403 { return unknownHost(data) ? .unreachable : .refused }
                    guard http.statusCode == 200, let hello = try? JSONDecoder().decode(MacWire.Hello.self, from: data) else { return .unreachable }
                    return .found(route, hello)
                }
            }
            var refused = false
            for await result in group {
                switch result {
                case .found:
                    group.cancelAll()
                    return result
                case .refused: refused = true
                case .unreachable: break
                }
            }
            return refused ? .refused : .unreachable
        }
    }

    /// The Mac as it describes itself now: its name, its addresses and whether it serves HTTPS on its Tailscale name.
    private nonisolated static func adopting(_ hello: MacWire.Hello, into mac: MacInfo) -> MacInfo {
        var mac = mac
        mac.id = hello.id
        mac.name = hello.name
        var addresses = hello.addresses
        if let tailscale = hello.tailscale { addresses.append(tailscale) }
        // Addresses from the pairing link that the Mac doesn't list now still go last, for a Mac that has more than one
        // network.
        for address in mac.addresses where !addresses.contains(address) { addresses.append(address) }
        mac.addresses = Array(addresses.prefix(8))
        mac.https = hello.https
        return mac
    }

    @discardableResult
    func probe(_ mac: MacInfo) async -> Route? {
        await startProbe(mac).value
    }

    /// The probe of the Mac that runs now, or a new one. It is registered before this returns, so a caller can wait
    /// for it without starting another.
    private func startProbe(_ mac: MacInfo) -> Task<Route?, Never> {
        if let task = probing[mac.id] { return task }
        if routes[mac.id] == nil, statuses[mac.id] != .unreachable, statuses[mac.id] != .refused { setStatus(.connecting, of: mac.id) }
        let candidates = candidates(for: mac)
        let session = session
        let task = Task { @MainActor [weak self] () -> Route? in
            let result = await Self.probe(candidates, key: mac.key, session: session)
            guard let self else { return nil }
            probing[mac.id] = nil
            probed[mac.id] = Date()
            return finishProbe(mac, result)
        }
        probing[mac.id] = task
        return task
    }

    private func finishProbe(_ mac: MacInfo, _ result: Probe) -> Route? {
        guard case let .found(route, hello) = result else {
            routes[mac.id] = nil
            if case .refused = result { setStatus(.refused, of: mac.id) } else { setStatus(.unreachable, of: mac.id) }
            return nil
        }
        routes[mac.id] = route
        answered[mac.id] = Date()
        let away = statuses[mac.id] == .unreachable || statuses[mac.id] == .refused
        update(mac, with: hello)
        answered[hello.id] = Date()
        setStatus(.connected, of: hello.id)
        // The songs shown while the Mac was away are the ones of its last answer, so a Mac that answers again lists
        // them anew.
        if away, current?.id == hello.id { Task { await refreshSongs() } }
        return route
    }

    /// Asks the Mac whether it answers now, also when it didn't answer a moment ago, and waits for its answer: Retry
    /// beside Not reachable, and the car's screen that just connected.
    func check(_ mac: MacInfo) async -> MacStatus {
        await probe(mac)
        return status(of: macs.first { $0.id == mac.id } ?? mac)
    }

    private func update(_ mac: MacInfo, with hello: MacWire.Hello) {
        guard let index = macs.firstIndex(where: { $0.id == mac.id }) else { return }
        if computes[hello.id] != hello.compute {
            computes[hello.id] = hello.compute
            defaults.set(try? JSONEncoder().encode(computes), forKey: "macComputes")
        }
        let updated = Self.adopting(hello, into: macs[index])
        guard updated != macs[index] else { return }
        if updated.id != mac.id {
            MacKeychain.set(updated.key, for: updated.id)
            MacKeychain.remove(mac.id)
            routes[updated.id] = routes[mac.id]
            routes[mac.id] = nil
        }
        macs[index] = updated
        saveMacs()
        if current?.id == mac.id { current = updated }
        onChange?()
    }

    private func setStatus(_ status: MacStatus, of id: String) {
        guard statuses[id] != status else { return }
        statuses[id] = status
        rememberStatuses()
        onChange?()
    }

    /// Keeps the Macs that didn't answer or refused the pairing key for the next launch.
    private func rememberStatuses() {
        var remembered: [String: String] = [:]
        for mac in macs {
            switch statuses[mac.id] {
            case .unreachable: remembered[mac.id] = "unreachable"
            case .refused: remembered[mac.id] = "refused"
            default: break
            }
        }
        defaults.set(remembered, forKey: "macStatuses")
    }

    func probeAll() {
        // Registered before this returns, so a request made right after waits for this probe instead of starting
        // another. A Mac that didn't answer at the last launch still fails a request at once until this probe finds it.
        for mac in macs { _ = startProbe(mac) }
    }

    /// Seconds since a Mac's last answer within which a request goes straight to the address that answered. Later, the
    /// Mac is asked first, with the probe's short timeouts of 3 or 8 seconds, instead of holding a play or a copy until
    /// the request's own timeout of 20 or 30 seconds runs out. Asking costs one round trip to a Mac that answers, and
    /// the open app asks every 20 seconds anyway, so a Mac that went away holds a request only within this many seconds
    /// of its last answer.
    nonisolated static let freshness: TimeInterval = 10

    /// How a request reaches a Mac.
    enum Reach: Equatable, Sendable {
        /// At the address that answered a moment ago.
        case route(Route)
        /// After asking each address of the Mac, or waiting for the probe that does it now.
        case probe
        /// Not now: the Mac didn't answer the last probe or refused the pairing key.
        case offline
    }

    /// How a request reaches a Mac from what the iPhone knows of it. Only requests that `ask` (a sync, Retry) probe a
    /// Mac that didn't answer; the others fail at once, so nothing on screen waits for a Mac that is away. The ticker,
    /// Bonjour and Retry probe it again, and its songs come back as soon as it answers.
    nonisolated static func reach(route: Route?, status: MacStatus?, answered: Date?, probing: Bool, asks: Bool, now: Date = Date()) -> Reach {
        if !asks, status == .unreachable || status == .refused { return .offline }
        if probing { return .probe }
        if let route, status == .connected, let answered, now.timeIntervalSince(answered) < freshness { return .route(route) }
        return .probe
    }

    private func reach(_ mac: MacInfo, asks: Bool) -> Reach {
        Self.reach(route: routes[mac.id], status: statuses[mac.id], answered: answered[mac.id], probing: probing[mac.id] != nil, asks: asks)
    }

    /// Where a request finds the Mac now. A Mac that didn't answer fails at once unless the request `asks`.
    func route(for mac: MacInfo, asks: Bool = false) async throws -> Route {
        switch reach(mac, asks: asks) {
        case let .route(route):
            return route
        case .offline:
            // The request fails at once, and the Mac is asked again behind it, so one that came back answers the next.
            if probing[mac.id] == nil, Date().timeIntervalSince(probed[mac.id] ?? .distantPast) > 10 { _ = startProbe(mac) }
            throw statuses[mac.id] == .refused ? Failure.refused : Failure.unreachable(mac.name)
        case .probe:
            if let route = await probe(mac) { return route }
            throw statuses[mac.id] == .refused ? Failure.refused : Failure.unreachable(mac.name)
        }
    }

    /// The Mac answered a moment ago at its last address, and no probe asks it now, so a planner can count on it.
    private func answers(_ mac: MacInfo) -> Route? {
        guard case let .route(route) = reach(mac, asks: false) else { return nil }
        return route
    }

    /// Asks the Macs that answered before, but not within `freshness`, whether they still answer, and waits at most
    /// `seconds` for them, so a planner only weighs Macs that answer now. A Mac that answers later isn't waited for: the
    /// iPhone does the work.
    func freshen(within seconds: TimeInterval) async {
        // A Mac known to be away isn't waited for, even while a probe asks it again: the iPhone does the work.
        let stale = macs.filter { mac in
            guard statuses[mac.id] == .connected || statuses[mac.id] == .connecting else { return false }
            return answers(mac) == nil
        }
        guard !stale.isEmpty else { return }
        for mac in stale { _ = startProbe(mac) }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, stale.contains(where: { probing[$0.id] != nil }), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func makeRequest(_ path: String, query: [URLQueryItem] = [], method: String = "GET", json: [String: Any]? = nil, mac: MacInfo,
                 route: Route) -> URLRequest {
        var components = URLComponents(url: route.base, resolvingAgainstBaseURL: false)!
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        // URLComponents leaves + as it is, and the Mac reads it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue(mac.key, forHTTPHeaderField: Self.keyHeader)
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        return request
    }

    /// One request to the Mac. A request that can't reach the address that worked last looks for the Mac again and
    /// tries once more. A Mac that didn't answer the last probe isn't asked unless the request `asks`.
    func call(_ path: String, query: [URLQueryItem] = [], method: String = "GET", json: [String: Any]? = nil, mac: MacInfo? = nil,
              timeout: TimeInterval = 20, asks: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard let mac = mac ?? current else { throw Failure.noMac }
        var attempt = 0
        while true {
            let route = try await route(for: mac, asks: asks)
            var request = makeRequest(path, query: query, method: method, json: json, mac: mac, route: route)
            request.timeoutInterval = timeout
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                // A Mac that doesn't serve on this address answers like one that doesn't know the key, so the words
                // tell them apart, and another address is tried.
                if http.statusCode == 403, Self.unknownHost(data) { throw URLError(.cannotConnectToHost) }
                if http.statusCode == 403 {
                    setStatus(.refused, of: mac.id)
                    throw Failure.refused
                }
                // Any other answer, a failed one too, says that the Mac is there.
                answered[mac.id] = Date()
                setStatus(.connected, of: mac.id)
                guard (200 ..< 300).contains(http.statusCode) else {
                    throw Failure.mac(String(data: data, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 } ?? "The Mac answered \(http.statusCode)")
                }
                return (data, http)
            } catch let error as URLError where attempt == 0 && error.code != .cancelled {
                attempt += 1
                routes[mac.id] = nil
            }
        }
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], mac: MacInfo? = nil, timeout: TimeInterval = 20, asks: Bool = false) async throws -> T {
        let (data, _) = try await call(path, query: query, mac: mac, timeout: timeout, asks: asks)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func post<T: Decodable>(_ path: String, _ json: [String: Any], mac: MacInfo? = nil, asks: Bool = false) async throws -> T {
        let (data, _) = try await call(path, method: "POST", json: json, mac: mac, asks: asks)
        return try JSONDecoder().decode(T.self, from: data)
    }

    @discardableResult
    func post(_ path: String, _ json: [String: Any], mac: MacInfo? = nil, asks: Bool = false) async throws -> Data {
        try await call(path, method: "POST", json: json, mac: mac, asks: asks).0
    }

    private func mac(_ id: String?) -> MacInfo? { macs.first { $0.id == id } }

    // MARK: Songs

    /// The current Mac's songs from its last answer, which show at launch before the Mac is asked, and while it doesn't
    /// answer.
    func listedSongs() -> [Song] {
        guard let mac = current, let listing = listings[mac.id] else { return [] }
        return SongAnalysisStore.shared.apply(to: listing.songs.map { $0.song(macID: mac.id) })
    }

    /// The current Mac's songs, with the keys that Analyze found for them filled in where the listing has none yet.
    func songs() async throws -> [Song] {
        guard let mac = current else { throw Failure.noMac }
        do {
            let library: MacWire.Library = try await get("/api/library", mac: mac)
            keep(library, of: mac.id)
            if library.pending > 0 { refreshSoon() }
            return SongAnalysisStore.shared.apply(to: library.songs.map { $0.song(macID: mac.id) })
        } catch {
            // The songs from the last answer, while the Mac can't be reached.
            if listings[mac.id] != nil { return listedSongs() }
            throw error
        }
    }

    func key(of song: Song) async throws -> (key: String?, bpm: Double?) {
        guard let entry = await entry(of: song) else { throw Failure.notAMacSong }
        struct Answer: Decodable {
            let key: String?
            let bpm: Double?
        }
        let answer: Answer = try await post("/api/key", ["song": entry.id], mac: mac(song.macID))
        return (answer.key, answer.bpm)
    }

    /// Lists the current Mac's songs in the library, for the songs face and CarPlay.
    func refreshSongs() async {
        guard let model = AppModel.shared else { return }
        guard current != nil else {
            model.library.macSongs = []
            return
        }
        guard let songs = try? await songs() else { return }
        if model.library.macSongs != songs { model.library.macSongs = songs }
    }

    /// The Mac reads the tags of new files in the background, and its answer says how many it hasn't read yet.
    private func refreshSoon() {
        guard refreshing == nil else { return }
        refreshing = Task {
            try? await Task.sleep(for: .seconds(3))
            refreshing = nil
            await refreshSongs()
        }
    }

    private func keep(_ library: MacWire.Library, of id: String) {
        listings[id] = library
        try? FileManager.default.createDirectory(at: Self.listingURL(id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(library).write(to: Self.listingURL(id), options: .atomic)
    }

    private static func listingURL(_ id: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacSongs/listing-\(MacCache.slug(id)).json")
    }

    private static func loadListing(_ id: String) -> MacWire.Library? {
        (try? Data(contentsOf: listingURL(id))).flatMap { try? JSONDecoder().decode(MacWire.Library.self, from: $0) }
    }

    /// The Mac's own entry of a song, which has the id that its requests take.
    func entry(of song: Song) async -> MacWire.LibrarySong? {
        guard case let .mac(macID, path) = song.source else { return nil }
        if let found = listings[macID]?.songs.first(where: { $0.path == path }) { return found }
        guard current?.id == macID else { return nil }
        _ = try? await songs()
        return listings[macID]?.songs.first { $0.path == path }
    }

    /// A cover is only asked from a Mac that answered: one that doesn't, or that the first probe of the launch still
    /// asks, would hold up the covers queued behind it, and the covers are asked again once the Mac answers.
    func cover(for song: Song) async -> Data? {
        switch song.source {
        case .local:
            return nil
        case let .mac(macID, _):
            guard let mac = mac(macID), statuses[macID] == .connected else { return nil }
            // Albums without a cover in any of their songs aren't asked for.
            let songs = listings[macID]?.songs ?? []
            guard songs.isEmpty || songs.contains(where: { $0.cover && $0.song(macID: macID).albumID == song.albumID }) else { return nil }
            return try? await call("/api/albumcover", query: [URLQueryItem(name: "artist", value: song.artist), URLQueryItem(name: "album", value: song.album)],
                                   mac: mac).0
        case let .macStream(macID):
            guard let mac = mac(macID), statuses[macID] == .connected else { return nil }
            return try? await call("/api/nowcover", mac: mac).0
        }
    }

    // MARK: Copies

    func estimatedSeconds(forBytes bytes: Int64) -> Double {
        let local = current.flatMap { routes[$0.id] }?.local ?? true
        return speeds.seconds(forBytes: bytes, local: local)
    }

    func cachedFile(for song: Song) -> URL? { cache.file(for: song, touch: false) }

    func isKept(_ song: Song) -> Bool { cache.isKept(song) }

    // MARK: Delete and Remove

    func syncedRoot(of macID: String) -> String? { listings[macID]?.synced }

    /// The Mac moves the files to its Trash. A user asked for it, so a Mac that didn't answer the last probe is asked
    /// too. The songs leave the listing that shows while the Mac doesn't answer, with the Mac's copies of the iPhone
    /// songs, and their copies in the cache are deleted.
    func trash(_ songs: [Song]) async throws -> [String] {
        guard let mac = current else { throw Failure.noMac }
        var paths: [String] = [], synced: [String] = []
        for song in songs {
            switch song.source {
            case let .mac(macID, path) where macID == mac.id: paths.append(path)
            case let .local(path): synced.append(path)
            default: break
            }
        }
        guard !paths.isEmpty || !synced.isEmpty else { return [] }
        let answer: MacWire.Trashed = try await post("/api/library/trash", ["paths": paths, "synced": synced], mac: mac, asks: true)
        let done = answer.moved + answer.synced + answer.missing
        if done.isEmpty, !answer.refused.isEmpty { throw Failure.mac("The Mac refused to delete those songs") }
        if var listing = listings[mac.id] {
            var gone = Set(answer.moved + answer.missing)
            if let root = listing.synced, !root.isEmpty {
                for path in answer.synced + answer.missing { gone.insert("\(root)/\(path)") }
            }
            listing.songs.removeAll { gone.contains($0.path) }
            keep(listing, of: mac.id)
        }
        for song in songs where !song.isLocal { cache.remove(song) }
        onChange?()
        return done
    }

    /// The Mac takes the folder out of its Settings > Remote, and its songs leave the listing.
    func unshare(root: String) async throws {
        guard let mac = current else { throw Failure.noMac }
        try await post("/api/library/unshare", ["folder": root], mac: mac, asks: true)
        if var listing = listings[mac.id] {
            listing.songs.removeAll { $0.path.hasPrefix(root + "/") }
            listing.folders.removeAll { $0 == root }
            keep(listing, of: mac.id)
        }
        onChange?()
    }

    func copy(_ song: Song, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if let file = cache.file(for: song, touch: false) {
            progress(1)
            return file
        }
        copyProgress[song.id, default: []].append(progress)
        if let task = copies[song.id] { return try await task.value }
        let task = Task { () throws -> URL in
            defer {
                copies[song.id] = nil
                copyProgress[song.id] = nil
            }
            return try await download(song)
        }
        copies[song.id] = task
        return try await task.value
    }

    private func reportCopy(_ id: String, _ value: Double) {
        copyProgress[id]?.forEach { $0(value) }
    }

    private func download(_ song: Song) async throws -> URL {
        guard case let .mac(macID, path) = song.source, let mac = mac(macID) else { throw Failure.notAMacSong }
        guard let entry = await entry(of: song) else { throw Failure.gone }
        if copyDelay > 0 { try await Task.sleep(for: .seconds(copyDelay)) }
        var name = (path as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        if name.isEmpty || name.hasPrefix(".") { name = "Song" + name }
        let target = cache.folder(for: song).appendingPathComponent(name)
        let id = song.id
        let (result, route) = try await transfer(mac) { [self] route in
            try await MacTransfer.download(makeRequest("/api/file", query: [URLQueryItem(name: "song", value: entry.id)], mac: mac, route: route), to: target) { p in
                Task { @MainActor in MacLink.shared.reportCopy(id, p) }
            }
        }
        speeds.add(bytes: result.bytes, seconds: result.seconds, local: route.local)
        defaults.set(try? JSONEncoder().encode(speeds), forKey: "macSpeeds")
        cache.add(song, at: target, hash: result.response.value(forHTTPHeaderField: "X-Content-Hash"))
        onChange?()
        // Stems are about 1.2 MB a second of song: they come along only on the same network.
        if route.local, entry.stems { Task { _ = await stems(for: song) } }
        return cache.file(for: song, touch: false) ?? target
    }

    /// A transfer that looks for the Mac again and tries once more when the address that worked last fails.
    private func transfer(_ mac: MacInfo, asks: Bool = false, _ run: (Route) async throws -> MacTransfer.Result) async throws -> (MacTransfer.Result, Route) {
        var attempt = 0
        while true {
            let route = try await route(for: mac, asks: asks)
            do {
                let result = try await run(route)
                answered[mac.id] = Date()
                return (result, route)
            } catch let error as URLError where attempt == 0 && error.code != .cancelled {
                attempt += 1
                routes[mac.id] = nil
            } catch let MacTransfer.Failure.status(403, body) where Self.unknownHost(Data(body.utf8)) {
                guard attempt == 0 else { throw URLError(.cannotConnectToHost) }
                attempt += 1
                routes[mac.id] = nil
            } catch MacTransfer.Failure.status(403, _) {
                setStatus(.refused, of: mac.id)
                throw Failure.refused
            }
        }
    }

    func stems(for song: Song) async -> URL? {
        if let url = cache.stems(for: song) { return url }
        if let task = stemCopies[song.id] { return await task.value }
        let task = Task { () -> URL? in
            defer { stemCopies[song.id] = nil }
            guard case let .mac(macID, _) = song.source, let mac = mac(macID), let entry = await entry(of: song), entry.stems else { return nil }
            let target = cache.folder(for: song).appendingPathComponent("song.stems")
            guard let (result, _) = try? await transfer(mac, { [self] route in
                try await MacTransfer.download(makeRequest("/api/stems", query: [URLQueryItem(name: "song", value: entry.id)] + Self.packedQuery, mac: mac,
                                                           route: route), to: target)
            }), (try? await unpackStems(at: target, bytes: result.bytes)) != nil else { return nil }
            cache.addStems(song, at: target)
            return cache.stems(for: song) ?? target
        }
        stemCopies[song.id] = task
        return await task.value
    }

    // MARK: Separating on a Mac

    /// A paired Mac as the stems planner sees it, with the song's entry in the Mac's folders when the Mac has it.
    struct StemsCandidate {
        var mac: MacInfo
        var entry: MacWire.LibrarySong?
        /// The content hash of the iPhone's file, which names the song for a Mac that has to receive it.
        var hash: String?
        var planner: StemsPlanner.Mac
    }

    /// The Macs that can separate the song now: paired, answering at their last address within `freshness` and new
    /// enough to separate for the iPhone. A Mac that doesn't answer, refused the pairing key or is being asked again is
    /// left out, so the iPhone never waits for it before it separates the song.
    func stemsCandidates(for song: Song, hash: String?) -> [StemsCandidate] {
        macs.compactMap { mac in
            guard let route = answers(mac), let compute = computes[mac.id] else { return nil }
            let entry = libraryEntry(of: song, on: mac.id, hash: hash)
            let sent = hash.map { sentForStems.contains("\(mac.id)|\($0)") } ?? false
            let startup = compute.warm == true ? StemsPlanner.macOverhead : StemsPlanner.macOverhead + (compute.startup ?? StemsPlanner.defaultMacColdStartup)
            let planner = StemsPlanner.Mac(id: mac.id, speed: compute.stems ?? StemsPlanner.defaultMacSpeed, busy: compute.busy,
                                           hasStems: entry?.stems ?? false, hasSong: entry != nil || sent,
                                           download: speeds.bytesPerSecond(local: route.local), upload: speeds.uploadBytesPerSecond(local: route.local),
                                           latency: TransferSpeeds.latency, startup: startup,
                                           packed: compute.packedStems == true ? speeds.packedPart : 1)
            return StemsCandidate(mac: mac, entry: entry, hash: hash, planner: planner)
        }
    }

    /// The Mac's entry of a song: the song itself for a song of that Mac, or a file with the same content, or with
    /// the same name and size while the Mac hasn't hashed it yet.
    private func libraryEntry(of song: Song, on macID: String, hash: String?) -> MacWire.LibrarySong? {
        let songs = listings[macID]?.songs ?? []
        if case let .mac(id, path) = song.source, id == macID { return songs.first { $0.path == path } }
        if let hash = hash ?? song.contentHash, let found = songs.first(where: { $0.hash == hash }) { return found }
        guard song.size > 0, let name = song.source.path.map({ ($0 as NSString).lastPathComponent }) else { return nil }
        return songs.first { $0.size == song.size && ($0.path as NSString).lastPathComponent == name }
    }

    enum StemsStep: Sendable {
        case upload, separation, download
    }

    /// Has a Mac separate the song's instruments and downloads the stems to `target`. A song that the Mac doesn't have
    /// is sent from `file` first. The Mac's job is stopped when the task is cancelled, and given up when its progress
    /// doesn't move for `stall` seconds.
    func separateStems(of song: Song, file: URL?, with candidate: StemsCandidate, to target: URL, stall: TimeInterval = 30,
                       progress: @escaping @MainActor (StemsStep, Double) -> Void) async throws -> URL {
        let mac = candidate.mac
        let started = try await startJob("/api/separate", [:], entry: candidate.entry, hash: candidate.hash, file: file, mac: mac) { value in
            Task { @MainActor in progress(.upload, value) }
        }
        let job = try await watch(started, mac: mac, stall: stall) { job in progress(.separation, job.progress ?? 0) }
        guard let path = job.file else { throw Failure.mac("The Mac has no stems for the song") }
        let (result, route) = try await transfer(mac) { [self] route in
            try await MacTransfer.download(makeRequest(path, query: Self.packedQuery, mac: mac, route: route), to: target) { value in
                Task { @MainActor in progress(.download, value) }
            }
        }
        speeds.add(bytes: result.bytes, seconds: result.seconds, local: route.local)
        try await unpackStems(at: target, bytes: result.bytes)
        defaults.set(try? JSONEncoder().encode(speeds), forKey: "macSpeeds")
        return target
    }

    /// Asks a Mac to encode the stems that it sends as AAC. A Mac that can't sends the stems file itself.
    private static let packedQuery = [URLQueryItem(name: "packed", value: "aac")]

    /// Unpacks stems that a Mac packed into the stems file that the iPhone plays, at the same place, and remembers the
    /// part of the size that the packed stems took for the next estimates. Stems that weren't packed stay as they are.
    private func unpackStems(at url: URL, bytes: Int64) async throws {
        guard StemsPack.isPacked(url) else { return }
        let unpacked = url.appendingPathExtension("unpacked")
        let start = Date()
        do {
            try await Task.detached(priority: .userInitiated) {
                try StemsPack.unpack(url, to: unpacked)
                try FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: unpacked, to: url)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: unpacked)
            throw error
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        speeds.addPacked(bytes: bytes, of: size)
        defaults.set(try? JSONEncoder().encode(speeds), forKey: "macSpeeds")
        log.info("stems: unpacked \(bytes / 1_000_000) MB into \(size / 1_000_000) MB in \(Date().timeIntervalSince(start), format: .fixed(precision: 2)) s")
    }

    struct WorkCandidate {
        var mac: MacInfo
        var entry: MacWire.LibrarySong?
        /// The content hash of the iPhone's file, which names the song for a Mac that has to receive it.
        var hash: String?
        var planner: WorkPlanner.Mac
    }

    /// The Macs that can transcribe the song's notes, time its lyrics or write them now: answering at their last address
    /// within `freshness`, with the model for the work, and with the song's stems or the model that separates them.
    func workCandidates(for song: Song, hash: String?, kind: WorkPlanner.Kind) -> [WorkCandidate] {
        macs.compactMap { mac in
            guard let route = answers(mac), let compute = computes[mac.id] else { return nil }
            let model = switch kind {
            case .notes: compute.notesModel
            case .lyrics: compute.lyricsModel
            case .write: compute.whisper
            }
            guard model == true else { return nil }
            let entry = libraryEntry(of: song, on: mac.id, hash: hash)
            let hasStems = entry?.stems ?? false
            guard hasStems || compute.stemsModel == true else { return nil }
            let sent = hash.map { sentForStems.contains("\(mac.id)|\($0)") } ?? false
            let startup = compute.warm == true ? StemsPlanner.macOverhead : StemsPlanner.macOverhead + (compute.startup ?? StemsPlanner.defaultMacColdStartup)
            let speed = switch kind {
            case .notes: compute.notes ?? WorkPlanner.defaultMacNotesSpeed
            case .lyrics: compute.lyrics ?? WorkPlanner.defaultMacLyricsSpeed
            case .write: compute.writing ?? WorkPlanner.defaultMacWriteSpeed
            }
            let planner = WorkPlanner.Mac(id: mac.id, speed: speed, stemsSpeed: compute.stems ?? StemsPlanner.defaultMacSpeed, startup: startup,
                                          busy: compute.busy, working: compute.working ?? false, hasStems: hasStems, hasSong: entry != nil || sent,
                                          download: speeds.bytesPerSecond(local: route.local), upload: speeds.uploadBytesPerSecond(local: route.local),
                                          latency: TransferSpeeds.latency)
            return WorkCandidate(mac: mac, entry: entry, hash: hash, planner: planner)
        }
    }

    enum WorkStep: Sendable {
        case upload, separation, work, download
    }

    /// Has a Mac transcribe notes (`/api/notes`), or time or write lyrics (`/api/lyrics`) for a song, and gives the
    /// result as JSON. A song that the Mac doesn't have is sent from `file` first. The Mac's job is stopped when the task is
    /// cancelled, and given up when it doesn't move for `stall` seconds, or for `quiet` seconds in a step without
    /// progress, such as the lyrics fit, and in a step that hasn't moved yet, such as a separation while the model loads.
    func work(_ path: String, _ body: [String: Any], with candidate: WorkCandidate, file: URL?, stall: TimeInterval = 30, quiet: TimeInterval = 60,
              progress: @escaping @MainActor (WorkStep, Double) -> Void) async throws -> Data {
        let mac = candidate.mac
        let started = try await startJob(path, body, entry: candidate.entry, hash: candidate.hash, file: file, mac: mac) { value in
            Task { @MainActor in progress(.upload, value) }
        }
        let job = try await watch(started, mac: mac, stall: stall, quiet: quiet) { job in
            // The Mac separates the song first when it has no stems for it.
            if job.step?.hasPrefix("Separating") == true { progress(.separation, job.progress ?? 0) } else { progress(.work, job.progress ?? 0) }
        }
        guard let result = job.file else { throw Failure.mac("The Mac has no result") }
        let (data, _) = try await call(result, mac: mac, timeout: 30)
        progress(.download, 1)
        return data
    }

    /// Starts a job for a song on a Mac: by its id on that Mac, or by the hash of the iPhone's file, which is sent
    /// first when the Mac doesn't have it.
    private func startJob(_ path: String, _ body: [String: Any], entry: MacWire.LibrarySong?, hash: String?, file: URL?, mac: MacInfo,
                          uploading: @escaping @Sendable (Double) -> Void) async throws -> MacWire.Job {
        var body = body
        if let entry {
            body["song"] = entry.id
            return try await post(path, body, mac: mac)
        }
        guard let hash else { throw Failure.notAMacSong }
        body["hash"] = hash
        do {
            return try await post(path, body, mac: mac)
        } catch Failure.mac("Send the song") {
            // Sending the song starts its separation, which a notes or lyrics job then joins.
            guard let file else { throw Failure.mac("Send the song") }
            let separation = try await sendForStems(file, hash: hash, mac: mac, progress: uploading)
            return path == "/api/separate" ? separation : try await post(path, body, mac: mac)
        }
    }

    /// Asks how a Mac's job goes until it's done, and stops the job when the task is cancelled or the job stops moving.
    private func watch(_ started: MacWire.Job, mac: MacInfo, stall: TimeInterval, quiet: TimeInterval = 0,
                       progress: @MainActor (MacWire.Job) -> Void) async throws -> MacWire.Job {
        var job = started
        if let error = job.error { throw Failure.mac(error) }
        guard let id = job.job else { throw Failure.mac("The Mac didn't start the job") }
        progress(job)
        do {
            var moved = (step: job.step, value: job.progress ?? 0, at: Date())
            while !job.done {
                try await Task.sleep(for: .seconds(StemsPlanner.poll))
                job = try await get("/api/job/\(id)", mac: mac)
                let value = job.progress ?? 0
                if job.step != moved.step || value > moved.value + 0.0001 {
                    moved = (job.step, value, Date())
                } else if Date().timeIntervalSince(moved.at) > (job.progress == nil || value == 0 ? max(stall, quiet) : stall) {
                    throw Failure.mac("The Mac's job stopped moving")
                }
                progress(job)
            }
        } catch {
            Task { _ = try? await call("/api/cancel/\(id)", method: "POST", mac: mac) }
            throw error
        }
        if let error = job.error { throw Failure.mac(error) }
        return job
    }

    /// Sends a song of the iPhone to a Mac that separates it, which keeps it apart from its folders.
    private func sendForStems(_ file: URL, hash: String, mac: MacInfo, progress: @escaping @Sendable (Double) -> Void) async throws -> MacWire.Job {
        let name = file.lastPathComponent
        let (result, route) = try await transfer(mac) { [self] route in
            var request = makeRequest("/api/separate/upload", method: "PUT", mac: mac, route: route)
            request.setValue(hash, forHTTPHeaderField: "X-Content-Hash")
            request.setValue(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "song", forHTTPHeaderField: "X-File-Name")
            return try await MacTransfer.upload(request, from: file, progress: progress)
        }
        speeds.addUpload(bytes: result.bytes, seconds: result.seconds, local: route.local)
        defaults.set(try? JSONEncoder().encode(speeds), forKey: "macSpeeds")
        sentForStems = Array((sentForStems.filter { $0 != "\(mac.id)|\(hash)" } + ["\(mac.id)|\(hash)"]).suffix(200))
        defaults.set(sentForStems, forKey: "macSentForStems")
        return try JSONDecoder().decode(MacWire.Job.self, from: result.body)
    }

    func keep(_ song: Song) async throws {
        if cache.file(for: song, touch: false) == nil { _ = try await copy(song) { _ in } }
        try cache.keep(song)
        onChange?()
    }

    // MARK: Playing on the Mac

    /// Plays a song of the Mac's folders on the Mac (or follows what the Mac plays now, for a song of another app), and
    /// gives the stream of the Mac's sound.
    func stream(_ song: Song) async throws -> (url: URL, headers: [String: String]) {
        guard let mac = mac(song.macID) else { throw Failure.notAMacSong }
        var expected: String?
        if case .mac = song.source {
            guard let entry = await entry(of: song) else { throw Failure.gone }
            expected = entry.id
            // The iPhone sets the key, tempo and instruments of the song, so the Mac's kept ones leave it alone.
            let job: MacWire.Job = try await post("/api/play", ["song": entry.id, "ownChanges": true], mac: mac)
            if let error = job.error { throw Failure.mac(error) }
            try await waitForSong(entry.id, job: job.job, mac: mac)
        } else {
            let state: MacWire.State = try await get("/api/state", mac: mac)
            take(state)
        }
        streaming = (mac, expected, expected == nil, false)
        startPolling()
        return try await listen(mac)
    }

    /// The stream of what the Mac plays: AAC in ADTS frames, endless. Opening it mutes the Mac's speakers.
    func listen(_ mac: MacInfo? = nil) async throws -> (url: URL, headers: [String: String]) {
        guard let mac = mac ?? streaming?.mac ?? current else { throw Failure.noMac }
        let route = try await route(for: mac)
        let url = makeRequest("/api/stream", query: [URLQueryItem(name: "format", value: "aac"), URLQueryItem(name: "client", value: clientID)],
                          mac: mac, route: route).url!
        return (url, [Self.keyHeader: mac.key])
    }

    /// The play job ends only once the Mac knows the key, which can take a listen, so the stream starts as soon as the
    /// Mac plays the song.
    private func waitForSong(_ id: String, job: String?, mac: MacInfo) async throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let state: MacWire.State = try await get("/api/state", mac: mac)
            if state.song == id {
                take(state)
                return
            }
            if let job {
                let status: MacWire.Job = try await get("/api/job/\(job)", mac: mac)
                if let error = status.error { throw Failure.mac(error) }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw Failure.mac("The Mac didn't start the song")
    }

    private func take(_ state: MacWire.State) {
        // The key only once the Mac plays the song that the iPhone streams and has stopped listening, since it names the
        // last song's key for a moment after a change.
        let key = streaming?.song != nil && state.song == streaming?.song && state.listening == false ? state.key : nil
        playback = MacPlayback(song: state.song, title: state.title, playing: state.playing, position: state.position, duration: state.duration,
                               speed: state.speed, shift: state.shift, separating: state.separating, key: key, at: Date())
        if let volumes = state.stemVolumes {
            sentVolumes = Dictionary(uniqueKeysWithValues: Stem.allCases.map { ($0, Float(volumes[$0.name.lowercased()] ?? 1)) })
        }
        if var current = streaming, let expected = current.song {
            if state.song == expected { current.seen = true }
            streaming = current
        }
    }

    /// Asks the Mac every second what it plays. A Mac that stops answering while the song streams ends the stream: the
    /// player plays the copy if it arrived, or stops with Not reachable. The short timeout and the probe after it find
    /// that out within 7 seconds on the same network and 12 from afar, where the stream itself would only stall.
    private func startPolling() {
        poller?.cancel()
        poller = Task {
            while !Task.isCancelled, let mac = streaming?.mac {
                do {
                    let state: MacWire.State = try await get("/api/state", mac: mac, timeout: 4)
                    if !Task.isCancelled { take(state) }
                } catch {
                    if !Task.isCancelled, streaming?.mac.id == mac.id, statuses[mac.id] == .unreachable || statuses[mac.id] == .refused {
                        AppModel.shared?.macStreamLost()
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// True once, when the song that streams ended on the Mac or the Mac moved on to another song.
    func streamEnded() -> Bool {
        guard var current = streaming, !current.ended, let playback else { return false }
        let moved = current.seen && current.song != nil && playback.song != current.song
        let finished = !playback.playing && (playback.duration ?? 0) > 1 && (playback.position ?? 0) >= (playback.duration ?? 0) - 0.5
        guard moved || finished && current.seen else { return false }
        current.ended = true
        streaming = current
        return true
    }

    /// Stops following the Mac: pauses the song there when asked, and closes this phone's stream, which unmutes the
    /// Mac's speakers.
    func endStream(pause: Bool) {
        guard let mac = streaming?.mac else { return }
        streaming = nil
        poller?.cancel()
        poller = nil
        liveTask?.cancel()
        liveTask = nil
        pendingLive = (nil, nil)
        playback = nil
        // The Mac's answers aren't waited for: a Mac that went away would hold up the song that the iPhone plays next.
        Task {
            if pause { _ = try? await post("/api/transport", ["action": "pause"], mac: mac) }
            await leave(mac)
        }
    }

    /// Closes this phone's stream, so the Mac plays aloud again.
    func leave(_ mac: MacInfo? = nil) async {
        guard let mac = mac ?? streaming?.mac ?? current else { return }
        _ = try? await post("/api/leave", ["client": clientID], mac: mac)
    }

    func send(_ command: RemoteCommand) async {
        guard let mac = streaming?.mac ?? current else { return }
        switch command {
        case .play:
            moved(playing: true)
            _ = try? await post("/api/transport", ["action": "play"], mac: mac)
        case .pause:
            moved(playing: false)
            _ = try? await post("/api/transport", ["action": "pause"], mac: mac)
        case .fromTheStart:
            moved(to: 0)
            _ = try? await post("/api/transport", ["action": "start"], mac: mac)
        case let .seek(seconds):
            moved(to: seconds)
            _ = try? await post("/api/transport", ["action": "seek", "seconds": max(0, seconds)], mac: mac)
        case let .semitones(value):
            pendingLive.key = value
            sendLiveSoon(mac)
        case let .speed(value):
            pendingLive.speed = value
            sendLiveSoon(mac)
        case let .volumes(volumes):
            for stem in Stem.allCases {
                let volume = volumes[stem] ?? 1
                guard abs(volume - (sentVolumes[stem] ?? 1)) > 0.001 else { continue }
                sentVolumes[stem] = volume
                _ = try? await post("/api/volume", ["stem": stem.name.lowercased(), "volume": Double((volume * 100).rounded() / 100)], mac: mac)
            }
        case let .loop(range):
            let body: [String: Any] = range.map { ["action": "set", "start": $0.lowerBound, "end": $0.upperBound] } ?? ["action": "clear"]
            _ = try? await post("/api/loop", body, mac: mac)
        }
    }

    /// A drag of the key or tempo control sends many values: only the last one in a quarter second goes to the Mac.
    private func sendLiveSoon(_ mac: MacInfo) {
        guard liveTask == nil else { return }
        liveTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            let live = pendingLive
            pendingLive = (nil, nil)
            liveTask = nil
            guard !Task.isCancelled else { return }
            var body: [String: Any] = [:]
            if let key = live.key { body["key"] = key > 0 ? "+\(key)" : "\(key)" }
            if let speed = live.speed { body["speed"] = (speed * 100).rounded() / 100 }
            guard !body.isEmpty else { return }
            _ = try? await post("/api/live", body, mac: mac)
        }
    }

    /// Moves the playback ahead of the Mac's next answer, so the time on screen doesn't jump back.
    private func moved(to seconds: TimeInterval? = nil, playing: Bool? = nil) {
        guard var current = playback else { return }
        if let seconds {
            current.position = seconds
        } else {
            current.position = current.heard(output: nil)
        }
        if let playing { current.playing = playing }
        current.at = Date()
        playback = current
    }

    /// The song that the Mac plays from another app, which can only stream.
    func nowPlaying() async -> Song? {
        guard let mac = current, let state: MacWire.State = try? await get("/api/state", mac: mac) else { return nil }
        // A song of the Mac's folders is in the library already.
        guard state.song == nil, let title = state.title, !title.isEmpty else { return nil }
        let app = state.app ?? state.sourceApp ?? mac.name
        return Song(id: "stream:\(mac.id):\(app):\(title)", source: .macStream(macID: mac.id), title: title, artist: state.artist ?? app, album: app,
                    trackNumber: 0, discNumber: 1, duration: state.duration ?? 0, size: 0, key: state.key, bpm: state.bpm)
    }

    // MARK: Links

    /// Reads a link on the Mac. yt-dlp reads a long playlist page by page, which takes longer than the usual 20 seconds
    /// that a request waits, and the Mac ends it after 40.
    func linkDetails(_ link: URL) async throws -> MacWire.LinkDetails {
        guard let mac = current else { throw Failure.noMac }
        let (data, _) = try await call("/api/link", method: "POST", json: ["link": link.absoluteString], mac: mac, timeout: 50)
        let answer = try JSONDecoder().decode(MacWire.LinkAnswer.self, from: data)
        if let details = answer.details { return details }
        if answer.needs == "yt-dlp" { throw Failure.needsDownloader }
        throw Failure.mac(answer.error ?? "The Mac couldn't read the link")
    }

    func download(link: URL, names: MacWire.LinkNames?, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let mac = current else { throw Failure.noMac }
        var body: [String: Any] = ["link": link.absoluteString, "mode": "file"]
        if let names {
            body["title"] = names.title
            body["artist"] = names.artist
            body["album"] = names.album
            body["cover"] = names.cover
        }
        var job: MacWire.Job = try await post("/api/open", body, mac: mac)
        guard let id = job.job else { throw Failure.mac(job.error ?? "The Mac couldn't download the link") }
        progress(0)
        let deadline = Date().addingTimeInterval(15 * 60)
        while !job.done {
            guard Date() < deadline else { throw Failure.mac("The download took too long") }
            try await Task.sleep(for: .milliseconds(500))
            job = try await get("/api/job/\(id)", mac: mac)
            if let value = job.progress { progress(min(1, value) * 0.8) }
        }
        if let error = job.error { throw Failure.mac(error) }
        guard let file = job.file else { throw Failure.mac("The Mac couldn't download the link") }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("link-\(UUID().uuidString)")
        let (result, _) = try await transfer(mac) { [self] route in
            try await MacTransfer.download(makeRequest(file, mac: mac, route: route), to: temporary) { p in progress(0.8 + p * 0.2) }
        }
        var name = Self.fileName(result.response) ?? (link.lastPathComponent.isEmpty ? "Song.m4a" : link.lastPathComponent)
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if name.hasPrefix(".") { name = "Song" + name }
        let target = Self.unique(Library.folder.appendingPathComponent(name))
        try FileManager.default.moveItem(at: temporary, to: target)
        await AppModel.shared?.library.scanLocal()
        progress(1)
        return target
    }

    /// The name in `Content-Disposition: inline; filename*=UTF-8''Song%20Name.m4a`.
    nonisolated static func fileName(_ response: HTTPURLResponse) -> String? {
        guard let header = response.value(forHTTPHeaderField: "Content-Disposition") else { return nil }
        for part in header.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if part.lowercased().hasPrefix("filename*=") {
                let value = part.dropFirst("filename*=".count)
                let encoded = value.range(of: "''").map { String(value[$0.upperBound...]) } ?? String(value)
                if let name = encoded.removingPercentEncoding, !name.isEmpty { return name }
            } else if part.lowercased().hasPrefix("filename=") {
                let name = part.dropFirst("filename=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if !name.isEmpty { return name }
            }
        }
        return nil
    }

    /// `Song.m4a`, or `Song 2.m4a` when that is taken.
    nonisolated static func unique(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var number = 2
        while true {
            let candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    /// Asks the Mac about the album every second while it adds it, which takes minutes for a long one. Once it is
    /// added, the folder sync brings its songs over.
    func addAlbum(link: URL, progress: @escaping @Sendable (AlbumStatus) -> Void) async throws -> AlbumStatus {
        guard let mac = current else { throw Failure.noMac }
        let status: AlbumStatus = try await post("/api/album", ["link": link.absoluteString], mac: mac)
        progress(status)
        return try await watchAlbum(status, progress: progress)
    }

    /// Follows an album that the Mac adds, also one that it started before the app was quit. The Mac goes on adding it
    /// while the iPhone is away, so a Mac that stops answering is asked again for a minute before the album counts as
    /// stopped. A Mac that doesn't know the album anymore was restarted, and it throws `gone`.
    func watchAlbum(_ started: AlbumStatus, progress: @escaping @Sendable (AlbumStatus) -> Void) async throws -> AlbumStatus {
        guard let mac = current else { throw Failure.noMac }
        var status = started
        let deadline = Date().addingTimeInterval(2 * 60 * 60)
        var lost: Date?
        while !status.done {
            guard Date() < deadline else { throw Failure.mac("Adding the album took too long") }
            try await Task.sleep(for: .seconds(lost == nil ? 1 : 5))
            do {
                status = try await get("/api/album/\(status.id)", mac: mac, asks: lost != nil)
                lost = nil
                progress(status)
            } catch Failure.mac {
                throw Failure.gone
            } catch let error as Failure where error == .refused {
                throw error
            } catch {
                try Task.checkCancellation()
                let since = lost ?? Date()
                lost = since
                if Date().timeIntervalSince(since) > 60 { throw error }
            }
        }
        if status.synced, status.added > 0 { try? await sync() }
        return status
    }

    // MARK: Folder sync

    func sync() async throws {
        if let syncTask { return try await syncTask.value }
        let task = Task { try await runSync() }
        syncTask = task
        defer { syncTask = nil }
        try await task.value
    }

    /// A sync that stopped before removing many files, until Delete Files or Keep Files answers it, or another sync
    /// runs without removing that many.
    private var stoppedSync: SyncStop?
    /// The stop whose reminder was put away, which shows again only for other files.
    private var dismissedSync: SyncStop?
    /// The answer that the next sync runs with.
    private var syncAnswer: SyncAnswer?

    var syncStop: SyncStop? { stoppedSync == dismissedSync ? nil : stoppedSync }

    func answerSyncStop(remove: Bool) async throws {
        guard let stop = stoppedSync else { return }
        syncAnswer = remove ? .remove(stop) : .keep(stop)
        try await sync()
        // A sync that was already running when the answer came didn't take it.
        if syncAnswer != nil { try await sync() }
    }

    func dismissSyncStop() {
        dismissedSync = stoppedSync
        onChange?()
    }

    private func runSync() async throws {
        guard let mac = current else { throw Failure.noMac }
        var state = SyncState.load()
        let answer = syncAnswer
        syncAnswer = nil
        let report: SyncReport
        do {
            report = try await SyncRun.run(root: Library.folder, remote: SyncRequests(link: self, mac: mac), state: &state, macID: mac.id,
                                           macName: mac.name, answer: answer)
        } catch Failure.mac(let text) where text.hasPrefix("No synced folder") {
            setHasSyncedFolder(false)
            AppModel.shared?.settings.syncedFolder = nil
            throw Failure.noSyncedFolder
        }
        setHasSyncedFolder(true)
        if AppModel.shared?.settings.syncedFolder != report.folder { AppModel.shared?.settings.syncedFolder = report.folder }
        if let stop = report.stop {
            if stoppedSync != stop {
                stoppedSync = stop
                onChange?()
            }
            throw SyncFailure.stopped
        }
        if stoppedSync != nil {
            stoppedSync = nil
            dismissedSync = nil
            onChange?()
        }
        state.save()
        lastSync = Date()
        if !report.actions.isEmpty { await AppModel.shared?.library.scanLocal() }
        if let failure = report.failures.first { throw failure.error }
    }

    /// The sync's requests to the Mac's Synced folder.
    private struct SyncRequests: SyncRemote {
        let link: MacLink
        let mac: MacInfo

        /// A header carries ASCII only, so every other byte of a path is percent-encoded.
        static let headerSafe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

        func list() async throws -> MacWire.SyncListing {
            // Nothing on screen waits for a sync, so it asks a Mac that didn't answer the last probe.
            try await link.get("/api/sync", mac: mac, asks: true)
        }

        func download(_ path: String, to destination: URL) async throws {
            let link = link, mac = mac
            _ = try await link.transfer(mac, asks: true) { route in
                try await MacTransfer.download(link.makeRequest("/api/sync/file", query: [URLQueryItem(name: "path", value: path)], mac: mac, route: route),
                                               to: destination)
            }
        }

        func upload(_ path: String, from file: URL, modified: Double, hash: String, replaces: String?) async throws {
            let link = link, mac = mac
            _ = try await link.transfer(mac, asks: true) { route in
                var request = link.makeRequest("/api/sync/file", method: "PUT", mac: mac, route: route)
                request.setValue(path.addingPercentEncoding(withAllowedCharacters: Self.headerSafe) ?? path, forHTTPHeaderField: "x-sync-path")
                request.setValue(String(modified), forHTTPHeaderField: "x-modified")
                request.setValue(hash, forHTTPHeaderField: "x-content-hash")
                request.setValue(replaces ?? "none", forHTTPHeaderField: "x-replaces")
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                return try await MacTransfer.upload(request, from: file)
            }
        }

        func delete(_ path: String, hash: String) async throws {
            try await link.post("/api/sync/delete", ["path": path, "hash": hash], mac: mac, asks: true)
        }

        func move(_ path: String, to: String, hash: String) async throws {
            try await link.post("/api/sync/move", ["from": path, "to": to, "hash": hash], mac: mac, asks: true)
        }
    }

    private func setHasSyncedFolder(_ value: Bool) {
        guard hasSyncedFolder != value else { return }
        hasSyncedFolder = value
        defaults.set(value, forKey: "macHasSyncedFolder")
    }

    // MARK: Schedules

    private func startSchedules() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacLink.shared.becameActive() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacLink.shared.enteredBackground() }
        }
        startTicker(every: 20)
    }

    /// The ticker of the open app, every 20 seconds, or of a song that plays in the background, every five minutes.
    /// A tolerance lets iOS fire it together with other timers.
    private func startTicker(every seconds: TimeInterval) {
        ticker?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: true) { _ in
            MainActor.assumeIsolated { MacLink.shared.tick() }
        }
        timer.tolerance = seconds / 4
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// In the background only the sync is left: no probes and no Bonjour browsing, and a timer every five minutes that
    /// fires only while a song keeps the app running.
    private func enteredBackground() {
        scheduleBackgroundSync()
        discovery.stop()
        startTicker(every: 300)
    }

    /// Bonjour browsing makes iOS ask for Local Network access, so it starts only once a Mac is paired or Pair a Mac
    /// opened, never on the first launch of an iPhone without a Mac.
    private var pairingOpened = false
    private var browses: Bool { pairingOpened || !macs.isEmpty }

    /// Pair a Mac opened, and after its camera question, Bonjour browsing starts, with iOS's Local Network question.
    func pairingStarted() {
        guard !pairingOpened else { return }
        pairingOpened = true
        log.info("Bonjour browsing starts for pairing")
        browseWhileActive()
    }

    private func browseWhileActive() {
        if UIApplication.shared.applicationState == .active { discovery.start() }
    }

    private func becameActive() {
        if browses { discovery.start() } else { log.info("Bonjour browsing waits for a paired Mac") }
        startTicker(every: 20)
        probeAll()
        cache.sweep()
        Task { await refreshSongs() }
        syncIfDue(after: 60)
    }

    /// Every 20 seconds while the app is open: how the Macs answer, and a sync every five minutes, also while a song
    /// plays in the background.
    private func tick() {
        let active = UIApplication.shared.applicationState == .active
        if active { probeAll() }
        // In the background the timer fires every five minutes, give or take its tolerance.
        if active || AppModel.shared?.player.isPlaying == true { syncIfDue(after: active ? 300 : 240) }
    }

    private func syncIfDue(after seconds: TimeInterval) {
        guard current != nil, !noSync, syncTask == nil, Date().timeIntervalSince(lastSync ?? .distantPast) > seconds else { return }
        lastSync = Date()
        Task { try? await sync() }
    }

    func scheduleBackgroundSync() {
        guard current != nil, hasSyncedFolder else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.syncTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        Task { try? await BGTaskScheduler.shared.submitTaskRequest(request) }
    }

    private static var registered = false

    /// iOS takes the task's handler only before the app finishes launching.
    static func registerBackgroundSync() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: syncTaskID, using: nil) { task in
            let work = Task { @MainActor in
                let link = MacLink.shared
                do {
                    try await link.sync()
                    task.setTaskCompleted(success: true)
                } catch {
                    task.setTaskCompleted(success: false)
                }
                link.scheduleBackgroundSync()
            }
            task.expirationHandler = { work.cancel() }
        }
    }
}
