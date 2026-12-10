import SwiftUI

/// Analyze in the heading of a list of songs: reads the keys of the songs that have none, one by one, until the whole
/// list has them. While it runs, it shows how many songs have a key (`3 of 12`), and a tap stops it. It shows only while
/// a song of the list has no key that Muskey can read, from a song on the iPhone or a song of a Mac that answers.
struct SongsAnalyzeButton: View {
    let songs: [Song]
    @Environment(AppModel.self) private var model

    var body: some View {
        let keys = model.keys
        if keys.isRunning(songs) {
            let progress = keys.progress(of: songs)
            Button {
                Haptics.tap()
                keys.stop(songs)
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: "\(progress.done) of \(progress.total)")
                        .monospacedDigit()
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.muted)
                }
                .font(Theme.font(12, .semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background { fill(progress) }
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Stop analysis")
            .accessibilityValue("\(progress.done) of \(progress.total) keys")
            .accessibilityIdentifier("analyze-progress")
        } else if keys.canAnalyze(songs) {
            Button {
                Haptics.tap()
                keys.analyze(songs)
            } label: {
                Text("Analyze")
                    .font(Theme.font(12, .semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Theme.fill, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Analyze keys")
            .accessibilityIdentifier("analyze")
        }
    }

    /// The capsule fills with honey as the keys arrive.
    private func fill(_ progress: (done: Int, total: Int)) -> some View {
        let share = progress.total > 0 ? Double(progress.done) / Double(progress.total) : 0
        return Capsule()
            .fill(Theme.fill)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(Theme.honeyTint)
                        .frame(width: proxy.size.width * share)
                        .animation(.easeOut(duration: 0.3), value: share)
                }
            }
            .clipShape(.capsule)
    }
}

/// Where a song's key goes while Analyze reads it: a small spinner while it is read now, and a faint dot while it waits.
struct SongsKeyWaiting: View {
    let id: String
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.keys.working.contains(id) {
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Key not found yet")
                .accessibilityIdentifier("key-reading")
        } else if model.keys.waiting.contains(id) {
            Circle()
                .fill(Theme.muted.opacity(0.5))
                .frame(width: 4, height: 4)
                .padding(.trailing, 4)
                .accessibilityLabel("Key not found yet")
                .accessibilityIdentifier("key-waiting")
        }
    }
}
