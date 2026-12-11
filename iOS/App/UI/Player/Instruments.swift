import SwiftUI

extension Stem {
    /// The instrument's orb in OKLCH (lightness, chroma, hue) in dark and light mode. The web remote (`Web/remote.js`)
    /// and the Mac HUD (`Sources/StemsView.swift`) use the same values.
    var tone: (dark: (l: Double, c: Double, h: Double), light: (l: Double, c: Double, h: Double)) {
        switch self {
        case .bass: ((0.515, 0.217, 42.7), (0.865, 0.1996, 42.7))
        case .drums: ((0.61, 0.126, 36), (0.96, 0.1159, 36))
        case .guitar: ((0.49, 0.136, 119.2), (0.84, 0.1251, 119.2))
        case .piano: ((0.415, 0.15, 275.2), (0.765, 0.138, 275.2))
        case .vocals: ((0.68, 0.193, 7.5), (1, 0.1776, 7.5))
        case .winds: ((0.53, 0.152, 95.2), (0.88, 0.1398, 95.2))
        case .other: ((0.56, 0.043, 7.5), (0.91, 0.0396, 7.5))
        }
    }

    /// The hue of the instrument, for its orb, its ring and its lane in the waveform.
    var hue: Double { tone.dark.h }

    /// The volume ring: at 100% the palette's ring (lightness 0.67, chroma 0.1), towards a dim grey at 0% (0.45, 0.05)
    /// and towards white with no chroma at 150%, in a straight line between those. Light mode mirrors the lightness, so
    /// a louder ring gets darker on the light background, up to near black at 150%.
    func ring(volume: Double, dark: Bool) -> UIColor {
        let v = min(1.5, max(0, volume))
        let lightness = v <= 1 ? 0.45 + 0.22 * v : 0.67 + 0.33 * (v - 1) / 0.5
        let chroma = v <= 1 ? 0.05 + 0.05 * v : 0.1 * (1 - (v - 1) / 0.5)
        return Theme.oklch(dark ? lightness : 1.12 - lightness, chroma, hue)
    }

    var symbol: String {
        switch self {
        case .bass: "hifispeaker.fill"
        case .drums: "metronome.fill"
        case .guitar: "guitars.fill"
        case .piano: "pianokeys"
        case .vocals: "music.mic"
        case .winds: "wind"
        case .other: "music.quarternote.3"
        }
    }
}

/// Instruments, as the HUD's circles with a volume ring like its halo: a slide up or down sets the volume from 0 to
/// 150%, a tap mutes or plays, a double tap sets 100%, and a long press plays that instrument alone.
struct InstrumentsSection: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        let player = model.player
        let changed = player.volumes.values.contains { abs($0 - 1) > 0.001 }
        VStack(spacing: 8) {
            // Beside Play all and Lock instruments, a 402 point iPhone has room for the pill's name only with the
            // gaps a little narrower, and a 375 point one has none: there the pill shows its glyph alone.
            ViewThatFits(in: .horizontal) {
                header(changed: changed, named: true, spacing: 10)
                header(changed: changed, named: true, spacing: 6)
                header(changed: changed, named: false, spacing: 10)
            }
            .animation(.snappy(duration: 0.2), value: changed)
            .animation(.snappy(duration: 0.28), value: ui.transcribeWide)
            .animation(.easeOut(duration: 0.2), value: player.instrumentsWaiting)
            .frame(minHeight: 30)
            .padding(.horizontal, 2)
            HStack(spacing: 0) {
                ForEach(Stem.displayOrder) { stem in
                    StemCircle(stem: stem)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    /// The name with Transcribe or the separation's progress after it, then Play all and Lock instruments at the end.
    private func header(changed: Bool, named: Bool, spacing: CGFloat) -> some View {
        let player = model.player
        return HStack(spacing: spacing) {
            HStack(spacing: spacing) {
                SectionLabel(text: "Instruments")
                    .fixedSize()
                // The progress sits in the header, apart from the volume rings, which it would look like. It needs
                // the room while it runs, and Transcribe waits for it anyway.
                if player.instrumentsWaiting {
                    SeparatingBar(progress: player.separationProgress ?? 0)
                        .transition(.opacity)
                } else if !ui.transcribeWide {
                    transcribePill(named: named)
                        .transition(.scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if changed {
                ResetButton(label: "Play all instruments") {
                    player.playAllInstruments()
                    Haptics.tick()
                }
                .accessibilityIdentifier("playAllInstruments")
                .transition(.scale.combined(with: .opacity))
            }
            LockToggle(title: "Lock instruments", isOn: player.keepInstruments, small: true) {
                player.toggleKeepInstruments()
                Haptics.tick()
            }
            .fixedSize()
            .accessibilityIdentifier("keepInstruments")
        }
    }
}

extension InstrumentsSection {
    /// Transcribe after the wide button was seen three times: a pill that opens the wide button again, whose line says
    /// what it needs when no instrument plays alone.
    private func transcribePill(named: Bool) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.28)) { ui.transcribePill = false }
            Haptics.tick()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "music.quarternote.3")
                    .font(.system(size: 9, weight: .bold))
                if named {
                    Text("Transcribe")
                        .font(Theme.font(11, .bold))
                }
            }
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Theme.fill, in: .capsule)
            .padding(.vertical, 10)
            .contentShape(.capsule)
            .padding(.vertical, -10)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Transcribe")
        .accessibilityIdentifier("transcribePill")
    }
}

/// How far the separation got toward the moment that the changed instruments play from, as a bar with "Separating" in
/// it. The fill pulses slowly, so a separation that moves the bar slowly never looks stalled.
private struct SeparatingBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                Capsule()
                    .fill(Theme.honeyTint)
                    .frame(width: max(proxy.size.height, proxy.size.width * min(1, max(0, progress))))
                    .phaseAnimator([false, true]) { fill, bright in
                        fill.opacity(bright ? 1 : 0.55)
                    } animation: { _ in .easeInOut(duration: 1.4) }
                    .animation(.linear(duration: 0.3), value: progress)
                Text("Separating")
                    .font(Theme.font(11, .bold))
                    .foregroundStyle(Theme.honeyText)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 22)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Separating")
        .accessibilityValue("\(Int((progress * 100).rounded()))%")
        .accessibilityIdentifier("separatingBar")
    }
}

private struct StemCircle: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let stem: Stem
    @State private var press: Press?
    @State private var hold: Task<Void, Never>?
    @State private var tappedAt: Date?

    private struct Press {
        var y: CGFloat
        var volume: Float
        var sliding = false
        var solo = false
    }

    var body: some View {
        let player = model.player
        let volume = player.volumes[stem] ?? 1
        // A changed instrument still plays as it was until its stem is separated, so a muted one keeps the look of one
        // that plays until it stops for real. The progress shows in the Instruments header.
        let waiting = abs(volume - 1) > 0.001 && player.instrumentsWaiting
        let muted = volume < 0.01 && !waiting
        let adjusting = press?.sliding == true
        let dark = scheme == .dark
        let arc = Color(stem.ring(volume: Double(volume), dark: dark))
        VStack(spacing: 3) {
            ZStack {
                // The glow sits under the volume ring, so the ring stays crisp, and moves with the orb.
                if !muted {
                    // The levels only run while the dock is open, since the closed dock keeps the circles out of sight.
                    LevelGlow(stem: stem, color: tone(dark: dark), volume: waiting && volume < 0.01 ? 1 : volume, live: player.isPlaying && model.dockOpen)
                        .frame(width: 35, height: 35)
                        .scaleEffect(adjusting ? 1.06 : 1)
                        .offset(y: adjusting ? -2 : 0)
                }
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(Theme.ink.opacity(0.1), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle()
                    .trim(from: 0, to: 0.75 * CGFloat(min(1.5, volume) / 1.5))
                    .stroke(muted ? Theme.failed.opacity(0.4) : arc, style: StrokeStyle(lineWidth: adjusting ? 4.5 : 3, lineCap: .round))
                    .rotationEffect(.degrees(135))
                    .animation(.snappy(duration: 0.15), value: volume)
                HundredTick()
                    .stroke(Theme.ink.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                disc(volume: waiting && volume < 0.01 ? 1 : volume, muted: muted, dark: dark)
                    .scaleEffect(adjusting ? 1.06 : 1)
                    .offset(y: adjusting ? -2 : 0)
            }
            .animation(.easeOut(duration: 0.15), value: muted)
            .padding(3)
            .frame(width: 48, height: 48)
            Text(name(volume: volume, muted: muted, adjusting: adjusting))
                .font(Theme.font(11, adjusting ? .heavy : .semibold))
                .monospacedDigit()
                .foregroundStyle(adjusting ? Theme.honeyText : muted ? Theme.muted.opacity(0.55) : Theme.ink)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: 48)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged(changed).onEnded(ended))
        .animation(.snappy(duration: 0.15), value: adjusting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stem.name)
        .accessibilityValue("\(Int((volume * 100).rounded()))%")
        .accessibilityIdentifier("stem-\(stem.name.lowercased())")
        .accessibilityAdjustableAction { direction in
            let step: Float = direction == .increment ? 0.1 : -0.1
            player.setVolume(volume + step, of: stem)
        }
    }

    private func name(volume: Float, muted: Bool, adjusting: Bool) -> String {
        if !muted, adjusting || abs(volume - 1) > 0.001 { return "\(Int((volume * 100).rounded()))%" }
        return stem.name
    }

    /// The orb's tone of the instrument, lit from inside while it plays.
    private func tone(dark: Bool) -> Color {
        let tone = dark ? stem.tone.dark : stem.tone.light
        return Color(Theme.oklch(tone.l, tone.c, tone.h))
    }

    /// An instrument that plays is a lit orb, dimmer the more it is turned down and brighter above 100%. One that is
    /// off is an unlit disc with red stripes.
    private func disc(volume: Float, muted: Bool, dark: Bool) -> some View {
        let glyph = Color(dark ? Theme.oklch(0.97, 0.015, stem.hue) : Theme.oklch(0.36, 0.07, stem.hue))
        return ZStack {
            if muted {
                Circle().fill(Theme.fill)
                Canvas { context, size in
                    var stripes = Path()
                    var x: CGFloat = -size.height
                    while x < size.width {
                        stripes.move(to: CGPoint(x: x, y: size.height))
                        stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                        x += 5.5
                    }
                    context.stroke(stripes, with: .color(Theme.failed.opacity(0.3)), lineWidth: 1.5)
                }
                .clipShape(.circle)
                Circle().strokeBorder(Theme.failed.opacity(0.28), lineWidth: 2)
            } else {
                Orb(color: tone(dark: dark), light: Double(volume), pressed: press != nil)
                    .animation(.snappy(duration: 0.15), value: volume)
            }
            Image(systemName: stem.symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(muted ? Theme.muted.opacity(0.5) : glyph)
        }
        .frame(width: 35, height: 35)
    }

    private func changed(_ value: DragGesture.Value) {
        let player = model.player
        if press == nil {
            press = Press(y: value.startLocation.y, volume: player.volumes[stem] ?? 1)
            hold?.cancel()
            hold = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, var current = press, !current.sliding else { return }
                current.solo = true
                press = current
                player.solo(stem)
                Haptics.flip()
            }
        }
        guard var current = press, !current.solo else { return }
        if !current.sliding {
            guard abs(value.translation.height) >= 8 else { return }
            current.sliding = true
            current.y = value.location.y
            hold?.cancel()
        }
        press = current
        // 150 points of travel for 100%, and a catch at 100% on the way through.
        var next = (max(0, min(1.5, current.volume + Float(current.y - value.location.y) / 150)) * 100).rounded() / 100
        if abs(next - 1) < 0.03 { next = 1 }
        let volume = player.volumes[stem] ?? 1
        guard abs(next - volume) > 0.001 else { return }
        let crossed = Int((volume * 20).rounded(.down)) != Int((next * 20).rounded(.down)) || next == 1
        player.setVolume(next, of: stem)
        if crossed { Haptics.tick() }
    }

    private func ended(_ value: DragGesture.Value) {
        hold?.cancel()
        let tapped = press.map { !$0.sliding && !$0.solo } ?? false
        press = nil
        guard tapped else { return }
        let player = model.player
        // A second tap within 350 ms sets the instrument back to 100% and playing. The first tap still mutes at once,
        // since waiting to tell the two apart would delay every tap.
        if let tappedAt, Date().timeIntervalSince(tappedAt) < 0.35 {
            self.tappedAt = nil
            player.setVolume(1, of: stem)
            Haptics.tick()
            return
        }
        tappedAt = Date()
        let volume = player.volumes[stem] ?? 1
        if volume < 0.01 {
            player.setVolume(1, of: stem)
        } else {
            // Every instrument muted plays nothing, so the last one stays on.
            let others = Stem.allCases.filter { $0 != stem && (player.volumes[$0] ?? 1) > 0.01 }
            guard !others.isEmpty else { return }
            player.setVolume(0, of: stem)
        }
        Haptics.tick()
    }
}

/// The mark at 100% on the volume ring.
private struct HundredTick: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = rect.width / 2
        let angle = (135 + 270 / 1.5) * Double.pi / 180
        var path = Path()
        path.move(to: CGPoint(x: center.x + cos(angle) * (radius - 2.5), y: center.y + sin(angle) * (radius - 2.5)))
        path.addLine(to: CGPoint(x: center.x + cos(angle) * (radius + 2.5), y: center.y + sin(angle) * (radius + 2.5)))
        return path
    }
}

/// The glow of the instrument's orb, as bright as its volume. While the song plays, it breathes with the instrument's
/// live level.
private struct LevelGlow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageCovered) private var covered
    let stem: Stem
    let color: Color
    let volume: Float
    let live: Bool

    var body: some View {
        let live = live && !covered
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !live)) { _ in
            let level = live ? Double(model.player.engine.stemLevel(stem)) : 0.7
            // The palette doubles the glow of the other orbs.
            OrbGlow(color: color, light: Double(volume) * (0.5 + 0.7 * level), radius: 9, strength: 2)
        }
        .allowsHitTesting(false)
    }
}
