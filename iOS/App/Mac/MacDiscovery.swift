import Foundation
import Network
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "MacLink")

/// Finds Macs on the local network by the `_muskey._tcp` service that a Mac advertises while its remote is on, and the
/// address that each one answers at. The TXT record carries the Mac's id, so a renamed Mac is still found.
@MainActor
final class MacDiscovery {
    struct Found: Equatable {
        var name: String
        var host: String
        var port: Int
    }

    /// By the Mac's id.
    private(set) var found: [String: Found] = [:]
    var onChange: (() -> Void)?

    private var browser: NWBrowser?
    private var resolving: [String: NWConnection] = [:]
    private var services: [String: String] = [:]

    func start() {
        guard browser == nil else { return }
        log.info("Bonjour browsing started")
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_muskey._tcp", domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.update(results) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            guard case .failed = state else { return }
            // The browser fails when the network goes away; a new one starts once it is back.
            MainActor.assumeIsolated {
                self?.stop()
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(10))
                    self?.start()
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        resolving.values.forEach { $0.cancel() }
        resolving = [:]
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var seen: Set<String> = []
        for result in results {
            guard case let .bonjour(txt) = result.metadata, let id = txt["id"], !id.isEmpty,
                  case let .service(name, _, _, _) = result.endpoint
            else { continue }
            seen.insert(id)
            if services[id] != name || found[id] == nil, resolving[id] == nil {
                services[id] = name
                resolve(result.endpoint, id: id, name: name)
            }
        }
        let gone = Set(found.keys).subtracting(seen)
        guard !gone.isEmpty else { return }
        for id in gone {
            found[id] = nil
            services[id] = nil
        }
        onChange?()
    }

    /// A Bonjour service has a name, not an address: a connection to it finds the address, then closes.
    private func resolve(_ endpoint: NWEndpoint, id: String, name: String) {
        let parameters = NWParameters.tcp
        // An IPv4 address goes in a URL as it is; an IPv6 one would need its interface.
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let connection = NWConnection(to: endpoint, using: parameters)
        resolving[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready:
                    if case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint, case let .ipv4(address) = host {
                        let text = "\(address)".split(separator: "%").first.map(String.init) ?? "\(address)"
                        self?.resolved(id, Found(name: name, host: text, port: Int(port.rawValue)))
                    }
                    connection.cancel()
                case .failed, .waiting:
                    connection.cancel()
                case .cancelled:
                    if self?.resolving[id] === connection { self?.resolving[id] = nil }
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            if connection.state != .cancelled { connection.cancel() }
        }
    }

    private func resolved(_ id: String, _ value: Found) {
        guard found[id] != value else { return }
        found[id] = value
        onChange?()
    }
}
