import SwiftUI

/// A feature that hears other apps, which needs System Audio Recording. Without the permission, Muskey works with files
/// and links, and a feature that was refused shows a reminder on its own control: the control turns red, with an ✕ in
/// its corner that dismisses the reminder and Open System Settings beside it.
enum CaptureFeature: String {
    /// Live system sound, and the hotkey's listen to a song that another app plays.
    case listen
    /// A key change of a song that another app plays.
    case pitch
    /// Slowing down a song that another app plays.
    case tempo
    /// Separating the instruments and vocals, which play through the pitch change.
    case stems
}

/// The red pill of a refused feature, with the ✕ in its corner and Open System Settings beside it.
struct CaptureReminderPill: View {
    let title: LocalizedStringKey
    var symbol: String? = nil
    var size: CGFloat = 11.5
    let open: () -> Void
    let dismiss: () -> Void
    /// What a click on the pill does, for the controls that try again when pressed.
    var press: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 7) {
            Button(action: { press?() }) {
                Label {
                    Text(title)
                } icon: {
                    if let symbol { Image(systemName: symbol) }
                }
                .labelStyle(SpacedLabel(spacing: size * 0.4))
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .fixedSize()
                .foregroundStyle(StripColors.text(.red, colorScheme))
                .padding(.horizontal, size * 0.85)
                .padding(.vertical, size * 0.4)
                .background(Capsule().fill(StripColors.tint(.red, strong: false, colorScheme)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(press == nil)
            .help("Needs System Audio Recording")
            .overlay(alignment: .topTrailing) { CaptureDismissButton(action: dismiss).offset(x: 5, y: -5) }
            Button("Open System Settings", action: open)
                .controlSize(.small)
                .focusable(false)
        }
    }
}

/// The ✕ in the corner of a reminder.
struct CaptureDismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 6.5, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 13, height: 13)
                .background(Circle().fill(Color.gray))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("Dismiss")
    }
}
