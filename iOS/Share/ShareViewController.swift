import UIKit

/// Muskey in the Share sheet of Safari, YouTube, YouTube Music, Spotify and any app that shares a web link or text with
/// a link in it. It has no screen: it finds the link, keeps it in the App Group, opens Muskey on the songs face with
/// it and ends at once.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The responder chain reaches the application only once the view is on screen.
        guard !started else { return }
        started = true
        Task { @MainActor in
            if let link = await sharedLink() {
                ShareInbox.put(link)
                _ = await openApp(ShareInbox.appURL(for: link))
            }
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    /// The first web or Spotify link that the other app shared: a URL, or text with a link in it.
    private func sharedLink() async -> URL? {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            if let url = await load(URL.self, from: provider), !url.isFileURL, let link = LinkFinder.find(in: url.absoluteString) { return link }
        }
        for provider in providers where provider.canLoadObject(ofClass: String.self) {
            if let text = await load(String.self, from: provider), let link = LinkFinder.find(in: text) { return link }
        }
        // Some apps put the text in the item itself rather than in an attachment.
        for item in extensionContext?.inputItems as? [NSExtensionItem] ?? [] {
            if let text = item.attributedContentText?.string, let link = LinkFinder.find(in: text) { return link }
        }
        return nil
    }

    private func load<T: _ObjectiveCBridgeable>(_ type: T.Type, from provider: NSItemProvider) async -> T? where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: type) { object, _ in continuation.resume(returning: object) }
        }
    }

    /// An extension can't reach `UIApplication.shared`, so the application is found by walking up the responder chain.
    private func openApp(_ url: URL) async -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication { return await application.open(url) }
            responder = current.next
        }
        return false
    }
}
