import SwiftUI
import AppKit

/// Reference-counted AppKit cursor coordinator so moving seamlessly across adjacent clickable rows
/// (with 0pt gap) never drops back to `.arrow` when the previous row's `mouseExited` fires after
/// the next row's `mouseEntered`.
@MainActor
final class PointerCursorCoordinator {
    static let shared = PointerCursorCoordinator()
    private var activeCount: Int = 0

    func enter() {
        activeCount += 1
        NSCursor.pointingHand.set()
    }

    func update() {
        if activeCount > 0 {
            NSCursor.pointingHand.set()
        }
    }

    func exit() {
        activeCount = max(0, activeCount - 1)
        if activeCount == 0 {
            NSCursor.arrow.set()
        } else {
            NSCursor.pointingHand.set()
        }
    }

    func resetAll() {
        activeCount = 0
        NSCursor.arrow.set()
    }
}

/// Real AppKit `NSTrackingArea` + `resetCursorRects` overlay that reliably renders
/// `NSCursor.pointingHand` inside borderless `.nonactivatingPanel` windows without blocking clicks.
private struct PointingHandTrackingView: NSViewRepresentable {
    func makeNSView(context: Context) -> PointingHandNSView {
        PointingHandNSView()
    }

    func updateNSView(_ nsView: PointingHandNSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }

    final class PointingHandNSView: NSView {
        private var trackingArea: NSTrackingArea?
        private var isInside: Bool = false

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Completely transparent to mouse clicks — SwiftUI buttons/toggles receive every click normally.
            nil
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            guard !isInside else {
                NSCursor.pointingHand.set()
                return
            }
            isInside = true
            PointerCursorCoordinator.shared.enter()
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.pointingHand.set()
        }

        override func mouseExited(with event: NSEvent) {
            guard isInside else { return }
            isInside = false
            PointerCursorCoordinator.shared.exit()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil && isInside {
                isInside = false
                PointerCursorCoordinator.shared.exit()
            }
        }
    }
}

extension View {
    func pointerCursor() -> some View {
        background(PointingHandTrackingView())
    }
}

/// Hercai flagship AI design system: Deep Obsidian Dark Gray + True Flat Slightly-Dark Red (#B91C1C).
enum HercaiTheme {
    // Layered neutral dark grays (inspired by Linear / Raycast / Claude Desktop)
    static let canvas = Color(red: 0.055, green: 0.059, blue: 0.067)       // #0E0F11
    static let sidebar = Color(red: 0.075, green: 0.078, blue: 0.088)      // #131416
    static let card = Color(red: 0.102, green: 0.106, blue: 0.122)         // #1A1B1F
    static let elevated = Color(red: 0.133, green: 0.141, blue: 0.161)     // #222429
    static let hover = Color(red: 0.165, green: 0.173, blue: 0.196)        // #2A2C32

    // Crisp hairline borders
    static let hairBorder = Color.white.opacity(0.075)
    static let strongBorder = Color.white.opacity(0.13)

    // True Flat Slightly-Dark Red (zero pink/rose hue)
    static let red = Color(red: 0.725, green: 0.110, blue: 0.110)          // #B91C1C
    static let redBright = Color(red: 0.863, green: 0.149, blue: 0.149)    // #DC2626
    static let redDeep = Color(red: 0.541, green: 0.082, blue: 0.082)      // #8A1515

    // Text hierarchy
    static let textPrimary = Color(red: 0.945, green: 0.949, blue: 0.961)
    static let textSecondary = Color(red: 0.596, green: 0.616, blue: 0.659)
    static let textMuted = Color(red: 0.420, green: 0.439, blue: 0.482)

    // Semantic
    static let success = Color(red: 0.165, green: 0.796, blue: 0.400)
    static let warning = Color(red: 0.953, green: 0.635, blue: 0.114)
}

struct HercaiPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(configuration.isPressed ? HercaiTheme.redDeep : HercaiTheme.red)
                    .opacity(isEnabled ? 1.0 : 0.38)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.white.opacity(0.12), lineWidth: 0.8)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct HercaiSecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(HercaiTheme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(configuration.isPressed ? HercaiTheme.hover : HercaiTheme.elevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(HercaiTheme.strongBorder, lineWidth: 0.8)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct StatusDot: View {
    let color: Color
    var size: CGFloat = 7
    var pulse: Bool = false
    @State private var pulsing = false

    var body: some View {
        ZStack {
            if pulse {
                Circle()
                    .fill(color.opacity(0.35))
                    .frame(width: pulsing ? size * 2.4 : size, height: pulsing ? size * 2.4 : size)
                    .opacity(pulsing ? 0 : 0.8)
                    .onAppear {
                        withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) {
                            pulsing = true
                        }
                    }
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2, height: size * 2)
    }
}

struct PillTag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(0.14)))
    }
}

/// Animated 5-bar live voice equalizer driven by microphone RMS level.
struct LiveVoiceBars: View {
    let level: Float
    let active: Bool

    private let multipliers: [CGFloat] = [0.45, 0.85, 1.0, 0.78, 0.5]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<5, id: \.self) { i in
                let dynamic = max(0.22, min(1.0, CGFloat(level) * multipliers[i] * 1.4))
                RoundedRectangle(cornerRadius: 2)
                    .fill(active ? .white : Color.white.opacity(0.75))
                    .frame(width: 2.5, height: 4 + (active ? dynamic * 13 : 4))
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 18)
    }
}

/// Fluid 11-bar organic `|||-||--||` voice spectrum driven by TimelineView + live microphone RMS.
struct AnimatedVoiceSpectrum: View {
    let level: Float
    let barCount: Int
    let maxHeight: CGFloat
    let barWidth: CGFloat

    init(level: Float, barCount: Int = 11, maxHeight: CGFloat = 46, barWidth: CGFloat = 3.5) {
        self.level = level
        self.barCount = barCount
        self.maxHeight = maxHeight
        self.barWidth = barWidth
    }

    private let weights: [Double] = [0.35, 0.62, 0.85, 0.55, 1.0, 0.78, 0.96, 0.52, 0.82, 0.60, 0.34]
    private let speeds: [Double]  = [4.1,  5.6,  6.8,  4.9,  7.4, 6.1,  7.1,  5.2,  6.4,  5.3,  4.3]
    private let phases: [Double]  = [0.0,  0.9,  1.7,  2.6,  0.4, 2.1,  1.2,  3.1,  0.7,  2.4,  1.5]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let energy = Double(max(0.0, min(1.0, level)))

            HStack(spacing: max(2.5, barWidth * 0.9)) {
                ForEach(0..<barCount, id: \.self) { i in
                    let w = weights[i % weights.count]
                    let sp = speeds[i % speeds.count]
                    let ph = phases[i % phases.count]
                    let wave = (sin(t * sp + ph) + 1.0) * 0.5
                    let idleRipple = 0.14 + wave * 0.18 * w
                    let activeBurst = energy * (0.35 + wave * 0.65) * w * 1.15
                    let norm = min(1.0, max(0.12, idleRipple + activeBurst))
                    let h = max(5, CGFloat(norm) * maxHeight)

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.96),
                                    HercaiTheme.redBright
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: barWidth, height: h)
                }
            }
            .frame(height: maxHeight)
        }
    }
}

/// Iconic animated Hercai brand orb: displays the glowing red H mark when idle,
/// and smoothly morphs into a live `|||-||--||` acoustic waveform with radiating crimson rings when listening.
struct HercaiVoiceOrb: View {
    let isListening: Bool
    let isBusy: Bool
    let audioLevel: Float

    @State private var breathe = false
    @State private var hovering = false
    @State private var ringRotation: Double = 0
    @State private var pulseWave1 = false
    @State private var pulseWave2 = false

    var body: some View {
        let reactiveScale: CGFloat = isListening
            ? 1.0 + CGFloat(min(0.14, audioLevel * 0.24))
            : (hovering ? 1.045 : (breathe ? 1.02 : 0.985))

        ZStack {
            // Soft deep crimson ambient glow
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            HercaiTheme.redBright.opacity(isListening ? 0.34 : (hovering ? 0.24 : 0.16)),
                            HercaiTheme.red.opacity(0.06),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 16,
                        endRadius: 96
                    )
                )
                .frame(width: 190, height: 190)
                .scaleEffect(reactiveScale * 1.06)

            // Concentric expanding acoustic waves while listening
            if isListening {
                Circle()
                    .stroke(HercaiTheme.redBright.opacity(pulseWave1 ? 0.0 : 0.55), lineWidth: 1.6)
                    .frame(width: pulseWave1 ? 174 : 114, height: pulseWave1 ? 174 : 114)
                    .onAppear {
                        pulseWave1 = false
                        withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) {
                            pulseWave1 = true
                        }
                    }

                Circle()
                    .stroke(HercaiTheme.red.opacity(pulseWave2 ? 0.0 : 0.42), lineWidth: 1.3)
                    .frame(width: pulseWave2 ? 174 : 114, height: pulseWave2 ? 174 : 114)
                    .onAppear {
                        pulseWave2 = false
                        withAnimation(.easeOut(duration: 1.8).delay(0.9).repeatForever(autoreverses: false)) {
                            pulseWave2 = true
                        }
                    }
            }

            // Outer orbiting crimson sheen ring
            Circle()
                .stroke(
                    AngularGradient(
                        colors: [
                            HercaiTheme.redBright.opacity(isListening || isBusy ? 0.95 : 0.55),
                            HercaiTheme.red.opacity(0.15),
                            Color.white.opacity(0.12),
                            HercaiTheme.redBright.opacity(isListening || isBusy ? 0.95 : 0.55)
                        ],
                        center: .center
                    ),
                    lineWidth: isListening ? 2.2 : 1.5
                )
                .frame(width: 126, height: 126)
                .rotationEffect(.degrees(ringRotation))
                .scaleEffect(reactiveScale)

            // Core matte obsidian circle
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.135, green: 0.140, blue: 0.158),
                            Color(red: 0.075, green: 0.078, blue: 0.090)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 112, height: 112)
                .overlay(
                    Circle()
                        .stroke(
                            isListening ? HercaiTheme.redBright.opacity(0.75) : Color.white.opacity(0.09),
                            lineWidth: 1
                        )
                )
                .shadow(color: .black.opacity(0.55), radius: 18, y: 8)
                .scaleEffect(reactiveScale)

            // Center morph: H logo -> live `|||-||--||` waveform when listening!
            ZStack {
                if isListening {
                    AnimatedVoiceSpectrum(level: audioLevel, barCount: 11, maxHeight: 44, barWidth: 3.2)
                        .transition(.scale(scale: 0.72).combined(with: .opacity))
                } else {
                    Group {
                        if let mark = HercaiBrandAssets.mark {
                            Image(nsImage: mark)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 50, height: 50)
                                .shadow(color: HercaiTheme.redBright.opacity(0.45), radius: 10, y: 2)
                                .opacity(isBusy ? 0.75 : 1.0)
                        } else {
                            Image(systemName: "cursorarrow.motionlines")
                                .font(.system(size: 32, weight: .semibold))
                                .foregroundStyle(HercaiTheme.redBright)
                        }
                    }
                    .transition(.scale(scale: 0.65).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.76), value: isListening)
        }
        .frame(width: 180, height: 180)
        .contentShape(Circle())
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.78), value: hovering)
        .animation(.easeOut(duration: 0.10), value: audioLevel)
        .onAppear {
            withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true)) {
                breathe = true
            }
            withAnimation(.linear(duration: isBusy ? 2.2 : 9.0).repeatForever(autoreverses: false)) {
                ringRotation = 360
            }
        }
    }
}
