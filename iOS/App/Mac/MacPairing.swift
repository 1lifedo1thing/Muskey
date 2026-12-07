import Foundation
import Security

/// Reads the pairing link of the Mac's Settings > Remote, from its QR code or pasted:
/// `https://mac.example.ts.net:25471/pair/<key>?id=<id>&name=<name>&addr=192.168.1.5,100.101.102.103&ts=mac.example.ts.net&https=1`.
/// The web remote opens the same link in a browser, which ignores everything after the key. A link from a Mac app
/// that doesn't add the query still pairs, by the host of the link; the Mac's id then comes from `/api/hello`.
/// `muskey://pair?link=<the link>` wraps the same link for the app's own URL scheme.
enum MacPairing {
    enum Failure: LocalizedError, Equatable {
        case notAPairingLink

        var errorDescription: String? { "That isn't a pairing link from Muskey on a Mac" }
    }

    static let defaultPort = 25471

    static func parse(_ url: URL) throws -> MacInfo {
        if url.scheme?.lowercased() == "muskey" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let inner = items.first(where: { $0.name == "link" })?.value.flatMap(URL.init(string:)), inner.scheme?.lowercased() != "muskey" else {
                throw Failure.notAPairingLink
            }
            return try parse(inner)
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty
        else { throw Failure.notAPairingLink }
        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == "pair", isKey(parts[1]) else { throw Failure.notAPairingLink }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        let tailnet = value("ts")?.lowercased()
        let https = value("https") == "1" || scheme == "https"
        var addresses = (value("addr") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let tailnet { addresses.append(tailnet) }
        // The link's own host, unless the query already names it.
        let linkHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if !addresses.contains(where: { $0.lowercased() == linkHost }) {
            // A name served over HTTPS goes last, after the local addresses; an address goes first.
            if isName(linkHost) { addresses.append(linkHost) } else { addresses.insert(linkHost, at: 0) }
        }
        let port = components.port ?? defaultPort
        return MacInfo(id: value("id") ?? "link:\(linkHost)", name: value("name") ?? linkHost, addresses: addresses, port: port,
                       key: parts[1], https: https)
    }

    /// A pairing key: 32 lowercase hex digits.
    static func isKey(_ text: String) -> Bool {
        text.count == 32 && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// A DNS name, as opposed to an IPv4 or IPv6 address.
    static func isName(_ host: String) -> Bool {
        guard !host.contains(":") else { return false }
        return host.split(separator: ".").count != 4 || !host.split(separator: ".").allSatisfy { UInt8($0) != nil }
    }

    /// The URL that reaches the Mac at one of its addresses: HTTPS for its Tailscale name while the Mac serves it,
    /// plain HTTP for an address, which the Mac only serves on its private networks.
    static func base(_ address: String, mac: MacInfo) -> URL? {
        let secure = mac.https && isName(address)
        let host = address.contains(":") ? "[\(address)]" : address
        return URL(string: "\(secure ? "https" : "http")://\(host):\(mac.port)")
    }
}

/// The pairing keys of the Macs, in the Keychain, readable after the first unlock so the background sync can use them.
enum MacKeychain {
    private static let service = "com.lowtechguys.Muskey.mac"

    static func set(_ key: String, for id: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
        let attributes: [String: Any] = [kSecValueData as String: Data(key.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    static func get(_ id: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func remove(_ id: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
        SecItemDelete(query as CFDictionary)
    }
}
