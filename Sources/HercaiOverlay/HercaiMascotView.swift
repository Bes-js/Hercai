import SwiftUI
import HercaiCore

/// Live operational states for the sculpted Hercai desktop companion.
public enum HercaiMascotMood: String, CaseIterable, Equatable, Sendable {
    case idle
    case listening
    case thinking
    case acting
    case talking
    case happy
    case sleepy
}

/// Exact high-precision cubic Bézier silhouette traced directly from Hercai's iconic `hercai-mark.png` flame-H mark,
/// normalized to a `200×200` coordinate space with subtle organic wing poise (`wingFlex`).
public struct HercaiMascotBodyShape: Shape {
    public var wingFlex: CGFloat

    public init(wingFlex: CGFloat = 0) {
        self.wingFlex = wingFlex
    }

    /// Backwards-compatible initializer alias.
    public init(earFlex: CGFloat) {
        self.wingFlex = earFlex
    }

    public var animatableData: CGFloat {
        get { wingFlex }
        set { wingFlex = newValue }
    }

    public func path(in rect: CGRect) -> Path {
        let sx = rect.width / 200.0
        let sy = rect.height / 200.0
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        // Disciplined wing micro-poise that preserves the iconic razor tips
        let fx = wingFlex * 2.4
        let fy = wingFlex * 2.0

        var path = Path()
        // Start at razor-sharp top-left flame tip
        path.move(to: p(30.0 - fx, 8.2 - fy))
        // Left wing inner curve sweeping down to the diagonal crossbar notch
        path.addCurve(
            to: p(90.6, 58.0),
            control1: p(60.5 - fx * 0.25, 11.2 - fy * 0.25),
            control2: p(90.6, 28.5)
        )
        path.addCurve(
            to: p(77.0, 109.2),
            control1: p(90.6, 78.5),
            control2: p(84.2, 95.5)
        )
        // Iconic diagonal Hercai crossbar sweeping up-right
        path.addCurve(
            to: p(112.4, 87.8),
            control1: p(94.5, 104.5),
            control2: p(109.2, 97.6)
        )
        // Right wing inner curve sweeping up to razor-sharp top-right flame tip
        path.addCurve(
            to: p(107.8, 60.0),
            control1: p(113.4, 78.2),
            control2: p(107.8, 70.0)
        )
        path.addCurve(
            to: p(170.0 + fx, 8.4 - fy),
            control1: p(107.8, 29.0),
            control2: p(139.0 + fx * 0.25, 11.4 - fy * 0.25)
        )
        // Right outer waist sweeping inward, then billowing out to the sculpted right hip
        path.addCurve(
            to: p(149.2, 52.0),
            control1: p(155.8 + fx * 0.2, 23.0 - fy * 0.15),
            control2: p(149.2, 37.5)
        )
        path.addCurve(
            to: p(180.6, 131.5),
            control1: p(149.2, 75.5),
            control2: p(180.6, 98.0)
        )
        // Right lower crescent tapering cleanly to the razor bottom-right tip
        path.addCurve(
            to: p(128.0, 191.4),
            control1: p(180.6, 162.5),
            control2: p(157.5, 184.5)
        )
        // Tall sculptural inner bottom arch rising to apex (100, 122)
        path.addCurve(
            to: p(132.6, 158.0),
            control1: p(131.6, 182.0),
            control2: p(133.2, 170.5)
        )
        path.addCurve(
            to: p(100.0, 122.0),
            control1: p(131.8, 136.5),
            control2: p(118.5, 122.0)
        )
        path.addCurve(
            to: p(67.4, 158.0),
            control1: p(81.5, 122.0),
            control2: p(68.2, 136.5)
        )
        path.addCurve(
            to: p(72.0, 191.4),
            control1: p(66.8, 170.5),
            control2: p(68.4, 182.0)
        )
        // Left lower crescent sweeping outward to sculpted left hip
        path.addCurve(
            to: p(18.8, 131.5),
            control1: p(42.5, 184.5),
            control2: p(18.8, 162.5)
        )
        // Left outer waist curving gracefully back up to razor-sharp top-left tip
        path.addCurve(
            to: p(50.0, 50.5),
            control1: p(18.8, 97.5),
            control2: p(50.0, 74.5)
        )
        path.addCurve(
            to: p(30.0 - fx, 8.2 - fy),
            control1: p(50.0, 36.0),
            control2: p(44.2 - fx * 0.2, 22.5 - fy * 0.15)
        )
        path.closeSubpath()
        return path
    }
}

/// Soft satin specular ridge hugging the sculpted curve of each flame wing.
private struct HercaiWingSpecularShape: Shape {
    let isLeft: Bool
    var wingFlex: CGFloat

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 200.0
        let sy = rect.height / 200.0
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        let fx = wingFlex * 2.0
        let fy = wingFlex * 1.6

        var path = Path()
        if isLeft {
            path.move(to: p(36.0 - fx * 0.8, 12.5 - fy * 0.8))
            path.addCurve(to: p(85.0, 58.0), control1: p(62.0, 15.5), control2: p(84.5, 34.0))
            path.addCurve(to: p(72.0, 78.0), control1: p(85.5, 67.0), control2: p(79.0, 74.0))
            path.addCurve(to: p(36.0 - fx * 0.8, 12.5 - fy * 0.8), control1: p(73.5, 45.0), control2: p(56.0, 22.0))
        } else {
            path.move(to: p(164.0 + fx * 0.8, 12.8 - fy * 0.8))
            path.addCurve(to: p(115.0, 58.5), control1: p(138.0, 15.8), control2: p(115.5, 34.5))
            path.addCurve(to: p(128.0, 78.0), control1: p(114.5, 67.5), control2: p(121.0, 74.0))
            path.addCurve(to: p(164.0 + fx * 0.8, 12.8 - fy * 0.8), control1: p(126.5, 45.5), control2: p(144.0, 22.4))
        }
        path.closeSubpath()
        return path
    }
}

/// Sculpted curved obsidian-glass faceplate visor seamlessly machined into the Hercai H torso.
private struct HercaiVisorShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func p(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + nx * w, y: rect.minY + ny * h)
        }

        // Sleek organic superellipse-shield: subtly arched brow, softly contoured lower cheekline
        var path = Path()
        path.move(to: p(0.50, 0.00))
        path.addCurve(to: p(0.99, 0.46), control1: p(0.84, 0.00), control2: p(1.00, 0.14))
        path.addCurve(to: p(0.50, 1.00), control1: p(0.98, 0.84), control2: p(0.80, 1.00))
        path.addCurve(to: p(0.01, 0.46), control1: p(0.20, 1.00), control2: p(0.02, 0.84))
        path.addCurve(to: p(0.50, 0.00), control1: p(0.00, 0.14), control2: p(0.16, 0.00))
        path.closeSubpath()
        return path
    }
}

/// Curved sapphire-glass top reflection arc inside the obsidian visor.
private struct HercaiVisorGlassSheen: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func p(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + nx * w, y: rect.minY + ny * h)
        }
        var path = Path()
        path.move(to: p(0.10, 0.34))
        path.addCurve(to: p(0.52, 0.03), control1: p(0.13, 0.11), control2: p(0.30, 0.03))
        path.addCurve(to: p(0.85, 0.17), control1: p(0.68, 0.03), control2: p(0.79, 0.08))
        path.addCurve(to: p(0.45, 0.22), control1: p(0.73, 0.17), control2: p(0.60, 0.19))
        path.addCurve(to: p(0.10, 0.34), control1: p(0.29, 0.26), control2: p(0.18, 0.30))
        path.closeSubpath()
        return path
    }
}

/// Real articulated dual-lip mouth contour morphing seamlessly between resting curves and 1:1 lip-sync visemes.
private struct HercaiArticulatedMouthShape: Shape {
    var openness: CGFloat     // 0.0 closed ... 1.0 wide open "A"
    var widthFactor: CGFloat  // 0.0 tight "O/U" ... 0.5 neutral ... 1.0 wide "E/I"
    var roundness: CGFloat    // 0.0 flat/wide ... 1.0 circular rounded
    var smileCurve: CGFloat   // -0.3 pensive ... 0 neutral ... +1.0 happy smile

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(openness, widthFactor), .init(roundness, smileCurve)) }
        set {
            openness = newValue.first.first
            widthFactor = newValue.first.second
            roundness = newValue.second.first
            smileCurve = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let clampedOpen = max(0, min(1, openness))
        let clampedWidth = max(0, min(1, widthFactor))
        let clampedRound = max(0, min(1, roundness))

        // Generous, unmistakable horizontal spread for E/I vs compact pursed ring for O/U
        let baseHalfW = rect.width * (0.24 + clampedWidth * 0.24) * (1.0 - clampedRound * 0.36)
        let halfW = max(rect.width * 0.17, baseHalfW)

        var path = Path()
        if clampedOpen < 0.06 {
            // Closed expressive lip contour (stroked cleanly)
            let cornerLift = smileCurve * rect.height * 0.24
            let midDrop = smileCurve * rect.height * 0.18
            let left = CGPoint(x: cx - halfW, y: cy - cornerLift * 0.62)
            let right = CGPoint(x: cx + halfW, y: cy - cornerLift * 0.62)
            path.move(to: left)
            path.addQuadCurve(
                to: right,
                control: CGPoint(x: cx, y: cy + midDrop)
            )
            return path
        }

        // Expressive articulated open vocal aperture: crisp upper lip + clear jaw drop
        let upperLift = rect.height * (0.10 + clampedOpen * (0.18 + clampedRound * 0.22))
        let lowerDrop = rect.height * (0.18 + clampedOpen * (0.50 + clampedRound * 0.10))
        let cornerY = cy - smileCurve * rect.height * 0.06 - clampedOpen * rect.height * 0.05

        let leftCorner = CGPoint(x: cx - halfW, y: cornerY)
        let rightCorner = CGPoint(x: cx + halfW, y: cornerY)
        let shoulder = halfW * (0.60 + clampedRound * 0.22)

        path.move(to: leftCorner)
        // Upper lip arc
        path.addCurve(
            to: rightCorner,
            control1: CGPoint(x: cx - shoulder, y: cornerY - upperLift),
            control2: CGPoint(x: cx + shoulder, y: cornerY - upperLift)
        )
        // Lower jaw / lip arc
        path.addCurve(
            to: leftCorner,
            control1: CGPoint(x: cx + shoulder, y: cornerY + lowerDrop),
            control2: CGPoint(x: cx - shoulder, y: cornerY + lowerDrop)
        )
        path.closeSubpath()
        return path
    }
}

/// Precision OLED eye lens shape that supports smooth focused brow tilting (`.acting`)
/// and analytical lower-lid lift (`.thinking`) natively without mask-bleed artifacts.
private struct HercaiOledEyeShape: Shape {
    let mood: HercaiMascotMood
    let isLeft: Bool

    func path(in rect: CGRect) -> Path {
        let base = Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) * 0.5, style: .continuous)
        switch mood {
        case .acting:
            // Sleek determined diagonal top-brow cut (~11° inward focus)
            let w = rect.width
            let h = rect.height
            let r = w * 0.48
            var p = Path()
            let leftTopY = isLeft ? rect.minY + h * 0.10 : rect.minY + h * 0.28
            let rightTopY = isLeft ? rect.minY + h * 0.28 : rect.minY + h * 0.10
            p.move(to: CGPoint(x: rect.minX, y: leftTopY + r * 0.45))
            p.addQuadCurve(to: CGPoint(x: rect.minX + r * 0.6, y: leftTopY), control: CGPoint(x: rect.minX, y: leftTopY))
            p.addLine(to: CGPoint(x: rect.maxX - r * 0.6, y: rightTopY))
            p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rightTopY + r * 0.45), control: CGPoint(x: rect.maxX, y: rightTopY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
            p.addCurve(
                to: CGPoint(x: rect.minX, y: rect.maxY - r),
                control1: CGPoint(x: rect.maxX, y: rect.maxY + r * 0.12),
                control2: CGPoint(x: rect.minX, y: rect.maxY + r * 0.12)
            )
            p.closeSubpath()
            return p

        case .thinking:
            // Analytical half-squint: crisp slightly raised bottom lid
            let h = rect.height
            let r = rect.width * 0.48
            let botY = rect.maxY - h * 0.18
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.minY + r))
            p.addCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY + r),
                control1: CGPoint(x: rect.minX, y: rect.minY - r * 0.10),
                control2: CGPoint(x: rect.maxX, y: rect.minY - r * 0.10)
            )
            p.addLine(to: CGPoint(x: rect.maxX, y: botY - r * 0.35))
            p.addQuadCurve(to: CGPoint(x: rect.maxX - r * 0.55, y: botY), control: CGPoint(x: rect.maxX, y: botY))
            p.addLine(to: CGPoint(x: rect.minX + r * 0.55, y: botY))
            p.addQuadCurve(to: CGPoint(x: rect.minX, y: botY - r * 0.35), control: CGPoint(x: rect.minX, y: botY))
            p.closeSubpath()
            return p

        default:
            return base
        }
    }
}

/// Studio-grade, modern architectural Hercai desktop companion.
/// Built directly from the exact `hercai-mark.png` flame-H silhouette with sculpted satin-anodized crimson lighting,
/// a seamlessly recessed obsidian-glass OLED visor, luminous expressive gaze-tracking eyes with organic blink physics,
/// and a real articulated mouth synchronized 1:1 with live TTS speech output (`SpeechLipSyncState`).
public struct HercaiMascotView: View {
    public var mood: HercaiMascotMood
    public var size: CGFloat
    public var showShadow: Bool
    /// Live microphone level (`0...1`) used during `.listening`.
    public var audioLevel: Float
    /// Real-time TTS lip-sync telemetry driven by `SpeechOutputManager` at 60Hz.
    public var speechLipSync: SpeechLipSyncState
    /// Normalized gaze vector (`-1...1` on x and y) pointing smoothly toward the active cursor/target.
    public var gazeVector: CGPoint
    /// Optional deterministic timestamp override (used for pixel-accurate previews and tests).
    public var fixedTime: Double?

    private let crimsonGlow = Color(red: 0.98, green: 0.22, blue: 0.22)
    private let emeraldGlow = Color(red: 0.18, green: 0.88, blue: 0.52)
    private let amberGlow = Color(red: 1.00, green: 0.74, blue: 0.26)
    private let pureWhite = Color(red: 0.99, green: 0.995, blue: 1.0)

    public init(
        mood: HercaiMascotMood = .idle,
        size: CGFloat = 82,
        showShadow: Bool = true,
        audioLevel: Float = 0.0,
        speechLipSync: SpeechLipSyncState = .silent,
        gazeVector: CGPoint = .zero,
        fixedTime: Double? = nil
    ) {
        self.mood = mood
        self.size = size
        self.showShadow = showShadow
        self.audioLevel = audioLevel
        self.speechLipSync = speechLipSync
        self.gazeVector = gazeVector
        self.fixedTime = fixedTime
    }

    public var body: some View {
        if let fixedTime {
            renderMascot(at: fixedTime)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                renderMascot(at: timeline.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func renderMascot(at t: Double) -> some View {
        // Reserve clean outer headroom inside `size` so levitation, tilt, shadow & halo never clip
        let bodySize = size * 0.85
        let scale = bodySize / 200.0
        let micEnergy = Double(min(1.0, max(0.0, audioLevel)))
        let vocalEnergy = Double(speechLipSync.isSpeaking ? speechLipSync.energy : 0)
        let effectiveMood: HercaiMascotMood = speechLipSync.isSpeaking ? .talking : mood

        // Refined, natural levitation physics
        let floatY: CGFloat = {
            switch effectiveMood {
            case .listening:
                return CGFloat(-2.4 - (2.2 + micEnergy * 2.2) * sin(t * 2.5))
            case .talking:
                return CGFloat(-2.2 - 1.6 * sin(t * 2.8) - vocalEnergy * 2.6)
            case .acting:
                return CGFloat(-2.0 - 1.4 * sin(t * 2.9))
            case .thinking:
                return CGFloat(-2.4 - 1.8 * sin(t * 1.7))
            case .happy:
                return CGFloat(-3.6 - 2.6 * sin(t * 3.1))
            case .sleepy:
                return CGFloat(0.6 - 1.0 * sin(t * 1.1))
            case .idle:
                return CGFloat(-1.8 - 1.7 * sin(t * 1.65))
            }
        }()

        // Subtle wing poise flexing cleanly with emotion & live voice cadence
        let wingFlex: CGFloat = {
            switch effectiveMood {
            case .listening: return CGFloat(0.45 + micEnergy * 0.55)
            case .talking:   return CGFloat(0.20 + vocalEnergy * 0.46)
            case .happy:     return CGFloat(0.62 + 0.14 * sin(t * 3.6))
            case .acting:    return 0.30
            case .thinking:  return CGFloat(-0.10 + 0.12 * sin(t * 1.9))
            case .sleepy:    return -0.36
            case .idle:      return CGFloat(0.10 * sin(t * 1.65))
            }
        }()

        let clampedGazeX = max(-1.0, min(1.0, gazeVector.x))
        let clampedGazeY = max(-1.0, min(1.0, gazeVector.y))

        let tiltDeg: Double = {
            switch effectiveMood {
            case .thinking:
                return -2.4 + sin(t * 1.5) * 1.6
            case .listening:
                return Double(clampedGazeX) * 2.6 + sin(t * 2.1) * 1.1
            case .talking:
                return Double(clampedGazeX) * 1.8 + sin(t * 3.4) * (0.9 + vocalEnergy * 1.5)
            case .happy:
                return sin(t * 3.1) * 2.4
            case .sleepy:
                return 2.4 + sin(t * 1.0) * 0.6
            default:
                return Double(clampedGazeX) * 2.2 + sin(t * 1.2) * 0.7
            }
        }()

        // Smooth ease-in-out natural blink (with occasional double-blink on cycle 2)
        let blinkAmount: CGFloat = {
            if effectiveMood == .sleepy { return 0.68 }
            if effectiveMood == .happy { return 0.0 }
            let cycle = t.truncatingRemainder(dividingBy: 8.8)
            func smoothBlink(_ start: Double, _ dur: Double) -> CGFloat {
                guard cycle >= start && cycle <= start + dur else { return 0 }
                let u = (cycle - start) / dur
                return CGFloat(sin(u * .pi))
            }
            let b1 = smoothBlink(3.85, 0.15)
            let b2 = smoothBlink(8.15, 0.14)
            let b3 = smoothBlink(8.38, 0.13)
            return max(b1, max(b2, b3))
        }()

        let lookX: CGFloat = {
            switch effectiveMood {
            case .thinking: return CGFloat(sin(t * 1.7)) * 4.4
            case .sleepy:   return 0
            default:        return clampedGazeX * 4.5
            }
        }()
        let lookY: CGFloat = {
            switch effectiveMood {
            case .thinking: return -2.4 + CGFloat(cos(t * 1.3)) * 0.8
            case .happy:    return -0.8
            case .sleepy:   return 1.8
            default:        return clampedGazeY * 2.4
            }
        }()

        let accentColor: Color = {
            switch effectiveMood {
            case .happy:     return emeraldGlow
            case .thinking:  return amberGlow
            case .listening: return crimsonGlow
            case .talking:   return crimsonGlow
            case .acting:    return Color(red: 1.0, green: 0.34, blue: 0.28)
            case .sleepy:    return Color(red: 0.76, green: 0.80, blue: 0.94)
            case .idle:      return crimsonGlow
            }
        }()

        let shadowScale = max(0.80, 1.0 - (abs(floatY) / 36.0))

        return ZStack {
            // 1. Acoustic radar halo while listening OR live vocal aura while speaking
            if effectiveMood == .listening {
                let p = t.truncatingRemainder(dividingBy: 1.65) / 1.65
                let p2 = (t + 0.82).truncatingRemainder(dividingBy: 1.65) / 1.65
                Circle()
                    .stroke(crimsonGlow.opacity(max(0, (1.0 - p) * (0.34 + micEnergy * 0.34))), lineWidth: 1.5 * scale)
                    .frame(width: (152 + 44 * p) * scale, height: (152 + 44 * p) * scale)
                Circle()
                    .stroke(crimsonGlow.opacity(max(0, (1.0 - p2) * (0.20 + micEnergy * 0.24))), lineWidth: 1.1 * scale)
                    .frame(width: (146 + 44 * p2) * scale, height: (146 + 44 * p2) * scale)
            } else if effectiveMood == .talking && vocalEnergy > 0.06 {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                crimsonGlow.opacity(0.14 + vocalEnergy * 0.20),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: bodySize * 0.18,
                            endRadius: size * 0.50
                        )
                    )
                    .scaleEffect(1.0 + CGFloat(vocalEnergy) * 0.08)
            } else if effectiveMood == .happy || effectiveMood == .acting || effectiveMood == .thinking {
                let pulse = 0.5 + 0.5 * sin(t * 2.6)
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [accentColor.opacity(0.12 + 0.07 * pulse), Color.clear],
                            center: .center,
                            startRadius: bodySize * 0.16,
                            endRadius: size * 0.50
                        )
                    )
            }

            // 2. Soft studio contact shadow gracefully grounded beneath the twin crescent tips
            if showShadow {
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [Color.black.opacity(0.30), Color.black.opacity(0.10), Color.clear],
                            center: .center,
                            startRadius: 2 * scale,
                            endRadius: 54 * scale
                        )
                    )
                    .frame(width: 108 * scale, height: 12 * scale)
                    .scaleEffect(x: shadowScale, y: shadowScale)
                    .offset(y: 101 * scale)
            }

            // 3. Sculpted Satin-Anodized 3D Crimson Flame-H Emblem + Recessed Obsidian OLED Visor
            ZStack {
                // Base 3D studio-lit crimson body
                HercaiMascotBodyShape(wingFlex: wingFlex)
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: Color(red: 0.99, green: 0.25, blue: 0.22), location: 0.00),
                                .init(color: Color(red: 0.89, green: 0.11, blue: 0.14), location: 0.45),
                                .init(color: Color(red: 0.66, green: 0.06, blue: 0.09), location: 0.85),
                                .init(color: Color(red: 0.48, green: 0.03, blue: 0.06), location: 1.00)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .shadow(color: Color(red: 0.40, green: 0.02, blue: 0.04).opacity(0.28), radius: 5 * scale, y: 3 * scale)

                // Soft satin subsurface lighting & smoothed specular wing sheen
                ZStack {
                    RadialGradient(
                        colors: [
                            Color(red: 1.00, green: 0.44, blue: 0.36).opacity(0.38),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.34, y: 0.26),
                        startRadius: 6 * scale,
                        endRadius: 102 * scale
                    )

                    HercaiWingSpecularShape(isLeft: true, wingFlex: wingFlex)
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.30), Color.white.opacity(0.05), Color.clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .blur(radius: 2.6 * scale)

                    HercaiWingSpecularShape(isLeft: false, wingFlex: wingFlex)
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.22), Color.white.opacity(0.03), Color.clear],
                                startPoint: .topTrailing,
                                endPoint: .bottomLeading
                            )
                        )
                        .blur(radius: 2.6 * scale)

                    // Precision inner Fresnel bevel rim
                    HercaiMascotBodyShape(wingFlex: wingFlex)
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.42),
                                    Color(red: 1.0, green: 0.56, blue: 0.50).opacity(0.08),
                                    Color(red: 1.0, green: 0.42, blue: 0.36).opacity(0.24)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 2.4 * scale
                        )
                }
                .clipShape(HercaiMascotBodyShape(wingFlex: wingFlex))

                // 4. Precision Recessed Obsidian-Glass OLED Face Visor (structurally fused into H bridge)
                visorFaceplate(
                    scale: scale,
                    mood: effectiveMood,
                    time: t,
                    lookX: lookX,
                    lookY: lookY,
                    blinkAmount: blinkAmount,
                    micEnergy: micEnergy,
                    vocalEnergy: vocalEnergy,
                    accentColor: accentColor,
                    tiltDeg: tiltDeg
                )
                .offset(y: 4.5 * scale)
            }
            .frame(width: bodySize, height: bodySize)
            .offset(y: floatY * scale)
            .rotationEffect(.degrees(tiltDeg))
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func visorFaceplate(
        scale: CGFloat,
        mood: HercaiMascotMood,
        time t: Double,
        lookX: CGFloat,
        lookY: CGFloat,
        blinkAmount: CGFloat,
        micEnergy: Double,
        vocalEnergy: Double,
        accentColor: Color,
        tiltDeg: Double
    ) -> some View {
        let visorW = 108.0 * scale
        let visorH = 59.0 * scale

        ZStack {
            // Crimson-anodized structural housing collar that cleanly bridges both H cheeks
            HercaiVisorShape()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.52, green: 0.04, blue: 0.07),
                            Color(red: 0.24, green: 0.02, blue: 0.04)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: visorW + 7.2 * scale, height: visorH + 6.6 * scale)
                .offset(y: 0.6 * scale)

            // Outer chamfer highlight along lower metallic rim of socket
            HercaiVisorShape()
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.50),
                            Color(red: 1.0, green: 0.50, blue: 0.45).opacity(0.40)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.5 * scale
                )
                .frame(width: visorW + 6.0 * scale, height: visorH + 5.4 * scale)

            // Pure OLED obsidian glass chamber
            ZStack {
                HercaiVisorShape()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(red: 0.10, green: 0.098, blue: 0.135),
                                Color(red: 0.050, green: 0.048, blue: 0.068),
                                Color(red: 0.022, green: 0.022, blue: 0.032)
                            ],
                            center: UnitPoint(x: 0.50, y: 0.36),
                            startRadius: 4 * scale,
                            endRadius: 62 * scale
                        )
                    )

                // Subtle mood-reactive internal OLED ambient bounce
                RadialGradient(
                    colors: [
                        accentColor.opacity(mood == .talking ? (0.14 + vocalEnergy * 0.22) : (mood == .listening ? (0.14 + micEnergy * 0.18) : 0.09)),
                        Color.clear
                    ],
                    center: UnitPoint(x: 0.50, y: 0.64),
                    startRadius: 2 * scale,
                    endRadius: 50 * scale
                )

                // Expressive Eyes + Real Articulated Lip-Sync Mouth inside clipped OLED glass
                VStack(spacing: 3.2 * scale) {
                    HStack(spacing: 22.5 * scale) {
                        oledEye(
                            isLeft: true,
                            scale: scale,
                            mood: mood,
                            blinkAmount: blinkAmount,
                            micEnergy: micEnergy,
                            vocalEnergy: vocalEnergy,
                            accentColor: accentColor
                        )
                        oledEye(
                            isLeft: false,
                            scale: scale,
                            mood: mood,
                            blinkAmount: blinkAmount,
                            micEnergy: micEnergy,
                            vocalEnergy: vocalEnergy,
                            accentColor: accentColor
                        )
                    }
                    .offset(x: lookX * scale, y: lookY * scale)

                    articulatedMouth(
                        scale: scale,
                        mood: mood,
                        time: t,
                        micEnergy: micEnergy,
                        accentColor: accentColor
                    )
                    .offset(x: lookX * 0.40 * scale, y: lookY * 0.22 * scale)
                }
                .offset(y: 1.2 * scale)

                // Curved sapphire-glass top reflection sheen shifting subtly with head tilt
                HercaiVisorGlassSheen()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.18), Color.white.opacity(0.03), Color.clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .offset(x: CGFloat(-tiltDeg) * 0.65 * scale)
                    .allowsHitTesting(false)

                // Razor-crisp inner glass rim highlight
                HercaiVisorShape()
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.22),
                                Color.white.opacity(0.04),
                                accentColor.opacity(0.22)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.2 * scale
                    )
            }
            .frame(width: visorW, height: visorH)
            .clipShape(HercaiVisorShape())
        }
    }

    @ViewBuilder
    private func oledEye(
        isLeft: Bool,
        scale: CGFloat,
        mood: HercaiMascotMood,
        blinkAmount: CGFloat,
        micEnergy: Double,
        vocalEnergy: Double,
        accentColor: Color
    ) -> some View {
        let eyeW: CGFloat = (mood == .listening ? 14.8 : 14.0) * scale
        let baseEyeH: CGFloat = {
            switch mood {
            case .listening: return 18.8 + CGFloat(micEnergy) * 2.2
            case .talking:   return 17.8 + CGFloat(vocalEnergy) * 1.6
            case .acting:    return 17.5
            case .thinking:  return 17.5
            case .happy:     return 17.0
            case .sleepy:    return 16.0
            case .idle:      return 18.0
            }
        }() * scale

        let openHeightFactor = max(0.10, 1.0 - blinkAmount * 0.90)
        let eyeCoreTop: Color = {
            switch mood {
            case .happy:    return Color(red: 0.78, green: 1.0, blue: 0.89)
            case .thinking: return Color(red: 1.0, green: 0.96, blue: 0.84)
            case .sleepy:   return Color(red: 0.84, green: 0.87, blue: 0.96)
            default:        return pureWhite
            }
        }()
        let eyeCoreBottom: Color = {
            switch mood {
            case .happy:    return Color(red: 0.42, green: 0.95, blue: 0.68)
            case .thinking: return Color(red: 0.98, green: 0.84, blue: 0.56)
            case .sleepy:   return Color(red: 0.66, green: 0.70, blue: 0.86)
            default:        return Color(red: 0.86, green: 0.90, blue: 0.97)
            }
        }()

        ZStack {
            if mood == .happy {
                // Sleek joyful upward crescent arc (EVE / Astro Bot signature smile-eye)
                Path { path in
                    let w = eyeW * 1.15
                    let h = baseEyeH * 0.54
                    path.move(to: CGPoint(x: 0, y: h * 0.84))
                    path.addQuadCurve(
                        to: CGPoint(x: w, y: h * 0.84),
                        control: CGPoint(x: w * 0.5, y: -h * 0.28)
                    )
                }
                .stroke(
                    eyeCoreTop,
                    style: StrokeStyle(lineWidth: 3.8 * scale, lineCap: .round)
                )
                .frame(width: eyeW * 1.15, height: baseEyeH * 0.54)
                .shadow(color: emeraldGlow.opacity(0.70), radius: 3.4 * scale)
            } else {
                let lens = HercaiOledEyeShape(mood: mood, isLeft: isLeft)

                ZStack {
                    // Clean lens-shaped OLED phosphor glow (zero mask bleed!)
                    lens
                        .fill(accentColor.opacity(mood == .sleepy ? 0.22 : 0.42))
                        .frame(width: eyeW * 1.15, height: baseEyeH * 1.08)
                        .blur(radius: 3.2 * scale)

                    // Crisp luminous ocular lens
                    lens
                        .fill(
                            LinearGradient(
                                colors: [eyeCoreTop, eyeCoreBottom],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: eyeW, height: baseEyeH)
                        .shadow(color: eyeCoreTop.opacity(0.38), radius: 2.0 * scale)

                    // Crisp micro-catchlight sparkle inside lens
                    if openHeightFactor > 0.44 {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 3.8 * scale, height: 3.8 * scale)
                            .offset(
                                x: -2.4 * scale,
                                y: (mood == .acting ? -1.4 : -4.0) * scale
                            )
                    }
                }
                .scaleEffect(x: 1.0 + blinkAmount * 0.12, y: openHeightFactor)
            }
        }
        .frame(width: 19 * scale, height: 21 * scale)
    }

    @ViewBuilder
    private func articulatedMouth(
        scale: CGFloat,
        mood: HercaiMascotMood,
        time t: Double,
        micEnergy: Double,
        accentColor: Color
    ) -> some View {
        let mouthBoxW = 44.0 * scale
        let mouthBoxH = 21.5 * scale

        let (openness, widthF, roundness, smileCurve): (CGFloat, CGFloat, CGFloat, CGFloat) = {
            if speechLipSync.isSpeaking {
                // 1:1 LIVE AUDIO / PHONEME LIP-SYNC!
                return (
                    CGFloat(speechLipSync.openness),
                    CGFloat(speechLipSync.width),
                    CGFloat(speechLipSync.roundness),
                    0.22
                )
            }
            switch mood {
            case .talking:
                // Speaking bubble active without live TTS audio: warm composed smile (never fake-flaps in silence)
                return (0.0, 0.56, 0.10, 0.50)
            case .happy:
                return (0.0, 0.74, 0.06, 0.96)
            case .listening:
                // Subtle responsive listening aperture reactive to incoming microphone volume
                let liveO = micEnergy > 0.10 ? CGFloat(min(0.46, micEnergy * 0.54)) : 0.0
                return (liveO, 0.42, 0.72, 0.25)
            case .thinking:
                let drift = CGFloat(sin(t * 1.9)) * 0.08
                return (0.0, 0.36, 0.08, -0.08 + drift)
            case .acting:
                return (0.0, 0.42, 0.05, 0.06)
            case .sleepy:
                return (0.0, 0.30, 0.14, 0.12)
            case .idle:
                return (0.0, 0.54, 0.08, 0.46)
            }
        }()

        let mouthShape = HercaiArticulatedMouthShape(
            openness: openness,
            widthFactor: widthF,
            roundness: roundness,
            smileCurve: smileCurve
        )
        let isOpen = openness >= 0.06
        let lipColor: Color = mood == .happy
            ? Color(red: 0.76, green: 1.0, blue: 0.88)
            : (mood == .sleepy ? Color.white.opacity(0.65) : pureWhite)

        ZStack {
            if isOpen {
                // Warm luminous ruby-coral vocal cavity interior (scales organically with voice)
                mouthShape
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(red: 1.00, green: 0.36, blue: 0.32).opacity(0.94),
                                Color(red: 0.66, green: 0.09, blue: 0.13).opacity(0.96),
                                Color(red: 0.22, green: 0.02, blue: 0.05)
                            ],
                            center: UnitPoint(x: 0.5, y: 0.68),
                            startRadius: 0.5 * scale,
                            endRadius: 15 * scale
                        )
                    )
                    .shadow(color: crimsonGlow.opacity(0.60), radius: 3.4 * scale)

                // Crisp luminous upper/lower lip rim framing the articulated vocal aperture
                mouthShape
                    .stroke(
                        lipColor.opacity(0.96),
                        style: StrokeStyle(lineWidth: 2.25 * scale, lineCap: .round, lineJoin: .round)
                    )
                    .shadow(color: accentColor.opacity(0.48), radius: 2.2 * scale)
            } else {
                // Sculpted closed expressive lip curve
                mouthShape
                    .stroke(
                        lipColor.opacity(0.94),
                        style: StrokeStyle(lineWidth: 2.65 * scale, lineCap: .round, lineJoin: .round)
                    )
                    .shadow(color: accentColor.opacity(0.38), radius: 2.4 * scale)
            }
        }
        .frame(width: mouthBoxW, height: mouthBoxH)
        .animation(.interactiveSpring(response: 0.08, dampingFraction: 0.80), value: speechLipSync)
    }
}
