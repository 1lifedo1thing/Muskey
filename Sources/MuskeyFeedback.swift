//
//  MuskeyFeedback.swift
//
//  What Muskey adds to FeedbackKit.swift: its endpoint and key, the lines about the permission and the features that
//  explain a report, and the settings that stay out of it.
//

import AppKit
import SwiftUI

extension FeedbackApp {
    @MainActor static let muskey = FeedbackApp(
        name: "Muskey",
        endpoint: URL(string: "https://api.lowtechguys.com/feedback")!,
        key: FEEDBACK_KEY,
        logSubsystem: LOG_SUBSYSTEM,
        // The `muskey` tool in Contents/Helpers, which hands `--keep-debug-logs-daemon` and what follows to `/bin/sh`.
        keptLogsProgram: "muskey",
        contactForm: { MuskeyFeedback.contactURL() },
        // Muskey has no channel of its own on the server yet, so the invite is the server's general one.
        discordInvite: URL(string: "https://discord.gg/99vACD8D5u")!,
        // Read as "Open #general on the low-tech guys server".
        discordServer: "low-tech guys",
        discordChannel: "general",
        discordIcon: MuskeyFeedback.discordIcon,
        accent: Color(red: 0.72, green: 0.14, blue: 0.23),
        messagePlaceholder: "what happened, and with which song or player",
        debugInfoContents: "Logs, settings and crash reports",
        // The pairing key of the web remote, the Whisper server (whose address can carry a token), the folders that
        // the web remote lists and the address it serves on, and the path of the login item.
        redactedSettings: "webremotekey|whisperserver|remotefolders|remoteaddress|loginitempath|token|secret|passw|email",
        summaryLines: MuskeyFeedback.summaryLines,
        uploadFields: { ["userid": ErrorReports.machineID] },
        permissions: MuskeyPermissions.rows
    )
}

// MARK: - MuskeyFeedback

@MainActor
enum MuskeyFeedback {
    static let window = FeedbackWindow(app: .muskey)

    /// The template image of the Discord logo, from its SVG, since Muskey has no asset catalog for images.
    static var discordIcon: Image {
        let image = NSImage(data: Data(discordSVG.utf8)) ?? NSImage(systemSymbolName: "bubble.left.and.bubble.right.fill", accessibilityDescription: nil) ?? NSImage()
        image.isTemplate = true
        return Image(nsImage: image).renderingMode(.template)
    }

    static func show(channel: FeedbackChannel? = nil) {
        window.show(channel: channel)
    }

    /// The contact form of lowtechguys.com, with the app and the Machine ID that Settings shows filled in.
    static func contactURL() -> URL {
        var components = URLComponents(string: "https://lowtechguys.com/contact")!
        components.queryItems = [URLQueryItem(name: "app", value: "Muskey"), URLQueryItem(name: "userid", value: ErrorReports.machineID)]
        return components.url ?? URL(string: "https://lowtechguys.com/contact?app=Muskey")!
    }

    /// The permission that decides whether Muskey hears other apps, and the switches that change what a report shows.
    static func summaryLines() -> [String] {
        let prefs = Preferences.shared
        let capture = switch AudioCapturePermission.status {
        case .granted: "allowed"
        case .denied: "not allowed (files and links only)"
        case .undetermined: "not asked (files and links only)"
        }
        return [
            "System Audio Recording: \(capture)",
            "Always listening: \(prefs.alwaysListen ? "on" : "off")",
            "Web remote: \(prefs.webRemote ? "on" : "off")",
            "Stems model: \(StemModel.installed ? "installed" : "not installed")",
        ]
    }

    private static let discordSVG = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24"><path fill="#000" d="M20.317 4.3698a19.7913 19.7913 0 00-4.8851-1.5152.0741.0741 0 00-.0785.0371c-.211.3753-.4447.8648-.6083 1.2495-1.8447-.2762-3.68-.2762-5.4868 0-.1636-.3933-.4058-.8742-.6177-1.2495a.077.077 0 00-.0785-.037 19.7363 19.7363 0 00-4.8852 1.515.0699.0699 0 00-.0321.0277C.5334 9.0458-.319 13.5799.0992 18.0578a.0824.0824 0 00.0312.0561c2.0528 1.5076 4.0413 2.4228 5.9929 3.0294a.0777.0777 0 00.0842-.0276c.4616-.6304.8731-1.2952 1.226-1.9942a.076.076 0 00-.0416-.1057c-.6528-.2476-1.2743-.5495-1.8722-.8923a.077.077 0 01-.0076-.1277c.1258-.0943.2517-.1923.3718-.2914a.0743.0743 0 01.0776-.0105c3.9278 1.7933 8.18 1.7933 12.0614 0a.0739.0739 0 01.0785.0095c.1202.099.246.1981.3728.2924a.077.077 0 01-.0066.1276 12.2986 12.2986 0 01-1.873.8914.0766.0766 0 00-.0407.1067c.3604.698.7719 1.3628 1.225 1.9932a.076.076 0 00.0842.0286c1.961-.6067 3.9495-1.5219 6.0023-3.0294a.077.077 0 00.0313-.0552c.5004-5.177-.8382-9.6739-3.5485-13.6604a.061.061 0 00-.0312-.0286zM8.02 15.3312c-1.1825 0-2.1569-1.0857-2.1569-2.419 0-1.3332.9555-2.4189 2.157-2.4189 1.2108 0 2.1757 1.0952 2.1568 2.419 0 1.3332-.9555 2.4189-2.1569 2.4189zm7.9748 0c-1.1825 0-2.1569-1.0857-2.1569-2.419 0-1.3332.9554-2.4189 2.1569-2.4189 1.2108 0 2.1757 1.0952 2.1568 2.419 0 1.3332-.946 2.4189-2.1568 2.4189Z"/></svg>

"""
}

// MARK: - Counted strings

extension String {
    /// The counted strings of FeedbackKit, which every app that hosts it supplies. Lunar's picks the plural form of
    /// the language that Limba shows. Muskey ships in English only, so this one keeps the catalog's form and writes
    /// the count like `FeedbackKit.spaced`, where Foundation would group it with the region's separator.
    init(counting count: Int, _ resource: LocalizedStringResource) {
        let text = String(localized: resource)
        let regional = String(format: "%lld", locale: resource.locale, count)
        let spaced = FeedbackKit.spaced(count)
        self = regional == spaced ? text : text.replacingOccurrences(of: regional, with: spaced)
    }
}
