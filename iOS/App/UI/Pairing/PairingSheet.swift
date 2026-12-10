import SwiftUI
import UIKit

/// Pair a Mac: scan the QR code in the Mac's Settings > Remote, or paste its link. A failure turns the camera frame
/// or the field red with a short pill, and Scan or Retry with an ✕.
struct PairingSheet: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var camera: CameraAccess = .checking
    @State private var link = ""
    @State private var phase: Phase = .idle
    /// A new scanner for each try, since one hands over a single code.
    @State private var scanAttempt = 0
    @FocusState private var linkFocused: Bool

    enum Source: Equatable { case scan, link }

    enum Phase: Equatable {
        case idle
        case pairing(Source)
        case paired(String)
        case failed(Source, URL?, SongsFailure)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    scanner
                    Text("Scan the code in the Mac's Settings > Remote")
                        .font(Theme.font(14, .medium))
                        .foregroundStyle(Theme.muted.opacity(0.8))
                        .multilineTextAlignment(.center)
                    if case let .failed(.scan, url, failure) = phase {
                        HStack(spacing: 8) {
                            Pill(text: failure.text, tint: Theme.redTint, textColor: Theme.redText)
                                .accessibilityIdentifier("pair-failure")
                            failureButtons(source: .scan, url: url, failure: failure)
                        }
                    }
                    linkField
                    if case let .paired(name) = phase {
                        HStack(spacing: 10) {
                            Pill(text: "Paired with \(name)", tint: Theme.sageTint, textColor: Theme.sageText)
                                .accessibilityIdentifier("paired")
                            Spacer(minLength: 0)
                            SongsCapsuleButton(title: "Done", tint: SongsPalette.honey, textColor: SongsPalette.honeyInk, height: 36) { dismiss() }
                        }
                        .padding(.top, 4)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .animation(.spring(duration: 0.3), value: phase)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationBackground(Theme.background)
        .presentationDragIndicator(.visible)
        .task {
            camera = await CameraAccess.request()
            // iOS asks for Local Network access once Bonjour browsing starts, so the question comes after the camera's,
            // when someone is pairing, and never at the first launch.
            model.macLink?.pairingStarted()
        }
        // The camera's view is laid out upright, so pairing keeps the screen upright over the songs face.
        .onAppear { OrientationLock.hold("pairing") }
        .onDisappear { OrientationLock.release("pairing") }
    }

    // MARK: Camera

    private var scanFailed: Bool {
        if case .failed(.scan, _, _) = phase { return true }
        return false
    }

    private var scanner: some View {
        ZStack {
            switch camera {
            case .authorized:
                if phase == .idle || scanFailed {
                    QRScannerView { code in pair(code, from: .scan) }
                        .id(scanAttempt)
                } else {
                    Color(white: 0)
                }
                viewfinder
            case .checking:
                Theme.fill
            case .unavailable:
                Theme.fill
                VStack(spacing: 10) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(Theme.muted.opacity(0.5))
                    Pill(text: "No camera").accessibilityIdentifier("no-camera")
                }
            case .denied:
                Theme.fill
                VStack(spacing: 10) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(Theme.muted.opacity(0.5))
                    Pill(text: "No camera access", tint: Theme.redTint, textColor: Theme.redText)
                    SongsCapsuleButton(title: "Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
        }
        .frame(maxWidth: 340)
        // A square for the camera; a short frame when there's nothing to show in it.
        .aspectRatio(camera == .unavailable || camera == .denied ? 1.9 : 1, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(scanFailed ? Theme.failed : Theme.cardLine, lineWidth: scanFailed ? 3 : 0.5)
        }
        .frame(maxWidth: .infinity)
    }

    /// Honey corners where the code goes.
    private var viewfinder: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height) * 0.62
            let arm = side * 0.18
            let rect = CGRect(x: (proxy.size.width - side) / 2, y: (proxy.size.height - side) / 2, width: side, height: side)
            Path { path in
                for (corner, dx, dy) in [(CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0), (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
                                         (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0), (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0)] {
                    path.move(to: CGPoint(x: corner.x, y: corner.y + dy * arm))
                    path.addLine(to: corner)
                    path.addLine(to: CGPoint(x: corner.x + dx * arm, y: corner.y))
                }
            }
            .stroke(SongsPalette.honey, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
    }

    // MARK: Link

    private var linkField: some View {
        HStack(spacing: 8) {
            // The field turns into the red pill, with the buttons beside it where Paste and Pair were, so the keyboard
            // never covers them. A tap on it, or the ✕, brings the link back to edit.
            if case let .failed(.link, url, failure) = phase {
                Button {
                    phase = .idle
                    linkFocused = true
                } label: {
                    Text(failure.text)
                        .font(Theme.font(16, .semibold))
                        .foregroundStyle(Theme.redText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .background(Theme.redTint, in: .rect(cornerRadius: 14, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pair-failure")
                failureButtons(source: .link, url: url, failure: failure)
            } else {
                editableLink
            }
        }
    }

    @ViewBuilder private var editableLink: some View {
        TextField("Pairing link", text: $link)
            .font(Theme.font(16))
            .foregroundStyle(Theme.ink)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .submitLabel(.go)
            .onSubmit { pair(link, from: .link) }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Theme.fill, in: .rect(cornerRadius: 14, style: .continuous))
            .focused($linkFocused)
            .accessibilityIdentifier("pairing-link")
        PasteButton(payloadType: String.self) { strings in
            guard let text = strings.first else { return }
            Task { @MainActor in
                link = text
                pair(text, from: .link)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(Theme.honeyText)
        let empty = link.trimmingCharacters(in: .whitespaces).isEmpty
        // A faded honey turns muddy on the dark page, so an empty field gives Pair the plain fill instead.
        SongsCapsuleButton(title: "Pair", tint: empty ? Theme.fill : SongsPalette.honey,
                           textColor: empty ? Theme.muted.opacity(0.6) : SongsPalette.honeyInk, height: 44) { pair(link, from: .link) }
            .disabled(empty || phase == .pairing(.link))
    }

    /// Scan after a code that isn't Muskey's or a key that changed, Retry when the Mac didn't answer, and the ✕. A
    /// pasted link that can't pair gets only the ✕, since it has to be edited or pasted again.
    @ViewBuilder private func failureButtons(source: Source, url: URL?, failure: SongsFailure) -> some View {
        let height: CGFloat = source == .link ? 44 : 30
        if failure == .notReachable, let url {
            SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText, height: height) {
                pair(url.absoluteString, from: source)
            }
            .accessibilityIdentifier("pair-retry")
        } else if source == .scan {
            SongsCapsuleButton(title: "Scan", tint: Theme.fill, textColor: Theme.ink, height: height) {
                Haptics.tap()
                phase = .idle
                scanAttempt += 1
            }
            .accessibilityIdentifier("pair-scan")
        }
        SongsDismissButton {
            phase = .idle
            scanAttempt += 1
        }
    }

    // MARK: Pairing

    private func pair(_ text: String, from source: Source) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme != nil, let mac = model.mac else {
            Haptics.tap()
            phase = .failed(source, nil, .notAPairingCode)
            return
        }
        // The keyboard would cover the result under the field.
        linkFocused = false
        phase = .pairing(source)
        Task {
            do {
                let info = try await mac.pair(with: url)
                if mac.current == nil { mac.current = info }
                state.macFailure = nil
                state.version += 1
                Haptics.flip()
                phase = .paired(info.name)
            } catch {
                Haptics.tap()
                // Pairing fails for a link that isn't Muskey's, a key that changed, or a Mac that doesn't answer.
                phase = .failed(source, url, SongsFailure.of(error) ?? .notReachable)
            }
        }
    }
}
