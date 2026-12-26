import SwiftUI
import AppKit
import HercaiCore
import HercaiModels
import HercaiCapture
import HercaiOverlay

private final class KeyableOnboardingWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Full-screen dimmed cinematic backdrop hosting the dead-center 8-step Hercai Storytelling Setup Wizard
/// with velvety crimson ambient glow/shadows and silky open/close animations on the Mac's primary display.
@MainActor
final class OnboardingWizardWindowController {
    private let controller: AppController
    private var window: KeyableOnboardingWindow?
    private let presentationState = OnboardingPresentationState()
    private var becameKeyObserver: NSObjectProtocol?

    private static var fullCoverLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
    }

    private static var aboveMenuBarLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
    }

    init(controller: AppController) {
        self.controller = controller
    }

    var isVisible: Bool {
        window?.isVisible == true
    }

    private static func primaryMacScreen() -> NSScreen? {
        if let builtInNotch = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            return builtInNotch
        }
        return NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first
    }

    func show() {
        controller.permissions.refresh()
        controller.modelHub.refreshInstalledStates()
        let screen = Self.primaryMacScreen()
        let fullFrame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        if let existing = window {
            existing.level = Self.fullCoverLevel
            existing.setFrame(fullFrame, display: true)
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            presentationState.phase = .hidden
            DispatchQueue.main.async { [weak self] in
                self?.presentationState.phase = .screenGlowIgnite
            }
            return
        }

        presentationState.phase = .hidden

        let win = KeyableOnboardingWindow(
            contentRect: fullFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.level = Self.fullCoverLevel
        win.isMovable = false
        win.appearance = NSAppearance(named: .darkAqua)
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rootView = OnboardingWizardOverlayContainer(
            controller: controller,
            presentation: presentationState,
            onOpenExternalSystemApp: { [weak self] in
                self?.window?.level = .normal
            },
            onIntroFinished: { [weak self] in
                if self?.window?.level == Self.fullCoverLevel {
                    self?.window?.level = Self.aboveMenuBarLevel
                }
            },
            onComplete: { [weak self] in
                self?.dismiss()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        win.contentViewController = hosting
        win.setFrame(fullFrame, display: true)
        self.window = win

        becameKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let w = self.window, self.presentationState.phase == .cardVisible else { return }
                w.level = Self.aboveMenuBarLevel
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)

        DispatchQueue.main.async { [weak self] in
            self?.presentationState.phase = .screenGlowIgnite
        }
    }

    func dismiss() {
        controller.completeOnboarding()
        if let obs = becameKeyObserver {
            NotificationCenter.default.removeObserver(obs)
            becameKeyObserver = nil
        }
        guard let win = window else { return }
        presentationState.phase = .dismissing
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
            win.orderOut(nil)
            self?.window = nil
        }
    }
}

private enum OnboardingIntroPhase: Int, Equatable {
    case hidden = 0
    case screenGlowIgnite = 1
    case wordmarkReveal = 2
    case cardVisible = 3
    case dismissing = 4
}

@MainActor
@Observable
private final class OnboardingPresentationState {
    var phase: OnboardingIntroPhase = .hidden
}

/// Choreographed full-screen cinematic intro covering the entire Mac display including the top menu bar.
private struct OnboardingWizardOverlayContainer: View {
    @Bindable var controller: AppController
    @Bindable var presentation: OnboardingPresentationState
    let onOpenExternalSystemApp: () -> Void
    let onIntroFinished: () -> Void
    let onComplete: () -> Void

    @State private var sequenceTask: Task<Void, Never>?
    @State private var shockwaveExpanded: Bool = false
    @State private var introHeroMounted: Bool = false

    private var isBackdropVisible: Bool {
        presentation.phase == .screenGlowIgnite ||
        presentation.phase == .wordmarkReveal ||
        presentation.phase == .cardVisible
    }

    private var isIntroHeroVisible: Bool {
        presentation.phase == .screenGlowIgnite || presentation.phase == .wordmarkReveal
    }

    private var isCardVisible: Bool {
        presentation.phase == .cardVisible
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(isBackdropVisible ? (isCardVisible ? 0.74 : 0.84) : 0.0)
                .ignoresSafeArea()
                .animation(.easeOut(duration: 0.36), value: presentation.phase)

            CrimsonCinematicGlowBackdrop(
                isBackdropVisible: isBackdropVisible,
                isIntroHeroVisible: isIntroHeroVisible,
                isCardVisible: isCardVisible
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            if introHeroMounted {
                CrimsonIntroEmblemView(
                    languageCode: controller.preferredLanguage,
                    phase: presentation.phase,
                    shockwaveExpanded: shockwaveExpanded
                )
                .scaleEffect(isCardVisible ? 1.14 : (isIntroHeroVisible ? 1.0 : 0.68))
                .opacity(isIntroHeroVisible ? 1.0 : 0.0)
                .allowsHitTesting(false)
                .animation(.spring(response: 0.44, dampingFraction: 0.82), value: presentation.phase)
            }

            OnboardingWizardView(
                controller: controller,
                onOpenExternalSystemApp: onOpenExternalSystemApp,
                onComplete: onComplete
            )
            .shadow(color: HercaiTheme.redBright.opacity(0.42), radius: 46, x: 0, y: 6)
            .shadow(color: Color.black.opacity(0.78), radius: 34, x: 0, y: 18)
            .scaleEffect(isCardVisible ? 1.0 : 0.90)
            .opacity(isCardVisible ? 1.0 : 0.0)
            .allowsHitTesting(isCardVisible)
            .animation(.spring(response: 0.48, dampingFraction: 0.86), value: presentation.phase)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(Color.clear)
        .ignoresSafeArea()
        .onChange(of: presentation.phase) { _, newPhase in
            if newPhase == .screenGlowIgnite {
                runIntroChoreography()
            } else if newPhase == .dismissing {
                sequenceTask?.cancel()
                sequenceTask = nil
                introHeroMounted = false
            }
        }
        .onDisappear {
            sequenceTask?.cancel()
            sequenceTask = nil
        }
    }

    private func runIntroChoreography() {
        sequenceTask?.cancel()
        introHeroMounted = true
        shockwaveExpanded = false
        withAnimation(.timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.90)) {
            shockwaveExpanded = true
        }
        sequenceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(440))
            guard !Task.isCancelled, presentation.phase == .screenGlowIgnite else { return }
            presentation.phase = .wordmarkReveal

            try? await Task.sleep(for: .milliseconds(840))
            guard !Task.isCancelled, presentation.phase == .wordmarkReveal else { return }
            presentation.phase = .cardVisible
            onIntroFinished()

            try? await Task.sleep(for: .milliseconds(480))
            guard !Task.isCancelled, presentation.phase == .cardVisible else { return }
            introHeroMounted = false
        }
    }
}

/// Velvety blazing crimson perimeter glow + soft breathing center bloom rendered on a padded
/// low-res Metal texture (`drawingGroup()`) and hardware-scaled edge-to-edge.
private struct CrimsonCinematicGlowBackdrop: View {
    let isBackdropVisible: Bool
    let isIntroHeroVisible: Bool
    let isCardVisible: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: isCardVisible ? (1.0 / 24.0) : (1.0 / 60.0), paused: !isBackdropVisible)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let spinDeg = (t * 68.0).truncatingRemainder(dividingBy: 360.0)
            let breathe = 0.5 + 0.5 * sin(t * 2.2)

            GeometryReader { geo in
                let lowW: CGFloat = 384
                let lowH: CGFloat = max(210, lowW * (geo.size.height / max(1, geo.size.width)))
                let pad: CGFloat = 14
                let edgeIntensity: Double = isCardVisible ? 0.50 : (isIntroHeroVisible ? 0.98 : 0.0)

                ZStack {
                    ZStack {
                        Rectangle()
                            .strokeBorder(
                                AngularGradient(
                                    colors: [
                                        HercaiTheme.redBright,
                                        Color(red: 1.0, green: 0.25, blue: 0.16),
                                        Color(red: 0.48, green: 0.02, blue: 0.07),
                                        HercaiTheme.red,
                                        Color(red: 1.0, green: 0.36, blue: 0.14),
                                        HercaiTheme.redBright
                                    ],
                                    center: .center,
                                    angle: .degrees(spinDeg)
                                ),
                                lineWidth: isCardVisible ? 4.0 : 7.5
                            )
                            .blur(radius: isCardVisible ? 7.0 : 9.5)

                        Rectangle()
                            .strokeBorder(
                                AngularGradient(
                                    colors: [
                                        Color.white.opacity(0.65),
                                        HercaiTheme.redBright,
                                        Color.clear,
                                        HercaiTheme.redBright.opacity(0.95),
                                        Color.clear,
                                        Color.white.opacity(0.65)
                                    ],
                                    center: .center,
                                    angle: .degrees(spinDeg + 40)
                                ),
                                lineWidth: isCardVisible ? 1.0 : 1.8
                            )
                            .blur(radius: 1.6)
                    }
                    .frame(width: lowW, height: lowH)
                    .padding(pad)
                    .drawingGroup()
                    .scaleEffect(x: geo.size.width / lowW, y: geo.size.height / lowH, anchor: .center)
                    .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                    .opacity(edgeIntensity)
                    .animation(.easeInOut(duration: 0.55), value: isCardVisible)
                    .animation(.easeOut(duration: 0.35), value: isBackdropVisible)

                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    HercaiTheme.redBright.opacity(isCardVisible ? 0.30 : 0.48),
                                    HercaiTheme.red.opacity(isCardVisible ? 0.14 : 0.22),
                                    Color.clear
                                ],
                                center: .center,
                                startRadius: 12,
                                endRadius: 170
                            )
                        )
                        .frame(width: 360, height: 360)
                        .drawingGroup()
                        .scaleEffect(isBackdropVisible ? (2.25 + breathe * 0.14) : 0.85)
                        .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                        .opacity(isBackdropVisible ? 1.0 : 0.0)
                        .animation(.easeOut(duration: 0.45), value: isBackdropVisible)
                }
            }
        }
    }
}

/// Strictly concentric Phase 1 & 2 center ignition inside a generous 560x560 canvas (zero clipping).
private struct CrimsonIntroEmblemView: View {
    let languageCode: String
    let phase: OnboardingIntroPhase
    let shockwaveExpanded: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let spinDeg = (t * 124.0).truncatingRemainder(dividingBy: 360.0)
            let reverseSpinDeg = (-t * 158.0).truncatingRemainder(dividingBy: 360.0)

            ZStack {
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [HercaiTheme.redBright, Color(red: 1.0, green: 0.44, blue: 0.24)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: shockwaveExpanded ? 1.0 : 4.0
                    )
                    .frame(width: 112, height: 112)
                    .scaleEffect(shockwaveExpanded ? 4.4 : 0.45)
                    .opacity(shockwaveExpanded ? 0.0 : 0.90)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                HercaiTheme.redBright.opacity(0.62),
                                HercaiTheme.red.opacity(0.24),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 20,
                            endRadius: 118
                        )
                    )
                    .frame(width: 240, height: 240)

                Circle()
                    .trim(from: 0.04, to: 0.42)
                    .stroke(
                        AngularGradient(
                            colors: [.clear, HercaiTheme.redBright, .white.opacity(0.92)],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .frame(width: 136, height: 136)
                    .rotationEffect(.degrees(spinDeg))

                Circle()
                    .trim(from: 0.14, to: 0.56)
                    .stroke(
                        AngularGradient(
                            colors: [.clear, HercaiTheme.red, HercaiTheme.redBright],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                    )
                    .frame(width: 172, height: 172)
                    .rotationEffect(.degrees(reverseSpinDeg))

                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.10, green: 0.10, blue: 0.12), Color(red: 0.05, green: 0.05, blue: 0.07)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 94, height: 94)
                        .overlay(
                            Circle()
                                .stroke(
                                    LinearGradient(
                                        colors: [HercaiTheme.redBright, HercaiTheme.red.opacity(0.45)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 1.6
                                )
                        )

                    if let mark = HercaiBrandAssets.mark {
                        Image(nsImage: mark)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 46, height: 46)
                    } else {
                        Image(systemName: "cursorarrow.motionlines")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(HercaiTheme.redBright)
                    }
                }

                VStack(spacing: 7) {
                    if let wm = HercaiBrandAssets.wordmark {
                        Image(nsImage: wm)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(height: 23)
                    } else {
                        Text("hercai")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    }

                    Text(HercaiL10n.t("Hoş Geldin", lang: languageCode).uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .tracking(3.4)
                        .foregroundStyle(.white.opacity(0.68))
                }
                .offset(y: 126)
                .opacity(phase == .wordmarkReveal ? 1.0 : 0.0)
                .scaleEffect(phase == .wordmarkReveal ? 1.0 : 0.94)
                .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.36), value: phase)
            }
            .frame(width: 560, height: 560)
            .drawingGroup()
        }
    }
}

// MARK: - Compact, Visual-First 8-Step Editorial Storytelling Setup Wizard

struct OnboardingWizardView: View {
    @Bindable var controller: AppController
    var onOpenExternalSystemApp: () -> Void = {}
    let onComplete: () -> Void

    private enum WizardStep: Int, CaseIterable {
        case welcome = 0
        case permissions = 1
        case speechModel = 2
        case voiceOutput = 3
        case provider = 4
        case behavior = 5
        case superpowers = 6
        case ready = 7

        var num: String { String(format: "%02d", rawValue + 1) }

        var title: String {
            switch self {
            case .welcome: return "Tanışma"
            case .permissions: return "İzinler"
            case .speechModel: return "Ses Algılama"
            case .voiceOutput: return "Sesli Yanıt"
            case .provider: return "Akıl Motoru"
            case .behavior: return "Kontrol Sende"
            case .superpowers: return "Gizli Güçler"
            case .ready: return "Sahne Senin"
            }
        }

        var headline: String {
            switch self {
            case .welcome: return "Mac’in artık seni dinliyor."
            case .permissions: return "Görmesi, duyması ve dokunması için."
            case .speechModel: return "Seni her kelimende duysun."
            case .voiceOutput: return "Kendi sesiyle cevap versin."
            case .provider: return "Hercai’nin beynini seç."
            case .behavior: return "Sınırları sen çiz."
            case .superpowers: return "Üç süper yetenek."
            case .ready: return "Sahne senin."
            }
        }
    }

    private enum SuperpowerTab: Int, CaseIterable {
        case smartCursor = 0
        case pushToTalk = 1
        case privacyAndRoutines = 2

        var icon: String {
            switch self {
            case .smartCursor: return "cursorarrow.motionlines"
            case .pushToTalk: return "option"
            case .privacyAndRoutines: return "lock.shield.fill"
            }
        }

        var title: String {
            switch self {
            case .smartCursor: return "Akıllı İmleç"
            case .pushToTalk: return "Bas-Konuş (⌥)"
            case .privacyAndRoutines: return "Gizlilik & Rutinler"
            }
        }

        var caption: String {
            switch self {
            case .smartCursor:
                return "Bağımsız akıllı imleç düşünürken, tıklarken veya yazarken durumunu canlı renkle gösterir; fareni oynatınca kontrol anında sana döner."
            case .pushToTalk:
                return "Sol Option (⌥) basılı tut: bırakınca komut uygulasın ya da temiz metin dikte etsin."
            case .privacyAndRoutines:
                return "Şifre ve banka uygulamaları yapay zekâdan otomatik gizlenir; tek kelimelik rutinlerle çok adımlı işleri anında başlatır."
            }
        }
    }

    @State private var step: WizardStep = .welcome
    @State private var goingForward: Bool = true
    @State private var selectedProvider: ProviderID = .codexCLI
    @State private var superpowerTab: SuperpowerTab = .smartCursor
    @State private var celebrationPop: CGFloat = 0.82

    private let surfaceBg = Color(red: 0.060, green: 0.064, blue: 0.076)
    private let sidebarBg = Color(red: 0.042, green: 0.045, blue: 0.055)
    private let cardBg = Color.white.opacity(0.042)
    private let borderCol = Color.white.opacity(0.095)

    private func L(_ tr: String) -> String {
        HercaiL10n.t(tr, lang: controller.preferredLanguage)
    }

    private var stageTransition: AnyTransition {
        .asymmetric(
            insertion: .offset(x: goingForward ? 20 : -20).combined(with: .opacity),
            removal: .offset(x: goingForward ? -20 : 20).combined(with: .opacity)
        )
    }

    private var activeDownloadsCount: Int {
        controller.modelHub.states.values.filter(\.isDownloading).count
    }

    private var progressFraction: Double {
        Double(step.rawValue + 1) / Double(WizardStep.allCases.count)
    }

    var body: some View {
        HStack(spacing: 0) {
            storySidebar
                .frame(width: 178)
                .background(sidebarBg)

            Rectangle()
                .fill(borderCol)
                .frame(width: 0.8)

            VStack(spacing: 0) {
                stageTopBar
                stageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                stageFooter
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                ZStack {
                    surfaceBg
                    RadialGradient(
                        colors: [HercaiTheme.red.opacity(0.12), Color.clear],
                        center: .topTrailing,
                        startRadius: 10,
                        endRadius: 320
                    )
                }
            )
        }
        .frame(width: 676, height: 492)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [HercaiTheme.redBright.opacity(0.50), Color.white.opacity(0.10), HercaiTheme.red.opacity(0.22)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.1
                )
        )
        .preferredColorScheme(.dark)
        .onAppear {
            selectedProvider = controller.providers.activeProviderID
            controller.modelHub.refreshInstalledStates()
        }
        .task {
            while !Task.isCancelled {
                controller.permissions.refresh()
                try? await Task.sleep(for: .milliseconds(900))
            }
        }
    }

    // MARK: - Sleek Compact Left Story Rail

    private var storySidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                if let wm = HercaiBrandAssets.wordmark {
                    Image(nsImage: wm)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 15)
                } else {
                    Text("hercai")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }

                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule()
                            .fill(LinearGradient(colors: [HercaiTheme.red, HercaiTheme.redBright], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(8, g.size.width * progressFraction))
                            .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.28), value: step)
                    }
                }
                .frame(height: 2.5)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 16)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(WizardStep.allCases, id: \.rawValue) { item in
                    let isCurrent = item == step
                    let isDone = item.rawValue < step.rawValue
                    let isLast = item == WizardStep.allCases.last

                    Button {
                        navigate(to: item)
                    } label: {
                        HStack(alignment: .top, spacing: 9) {
                            VStack(spacing: 0) {
                                ZStack {
                                    Circle()
                                        .fill(
                                            isCurrent
                                                ? HercaiTheme.red
                                                : (isDone ? HercaiTheme.success.opacity(0.20) : Color.white.opacity(0.055))
                                        )
                                        .frame(width: 20, height: 20)
                                        .overlay(
                                            Circle()
                                                .stroke(
                                                    isCurrent
                                                        ? HercaiTheme.redBright
                                                        : (isDone ? HercaiTheme.success.opacity(0.65) : Color.white.opacity(0.11)),
                                                    lineWidth: 1.0
                                                )
                                        )

                                    if isDone {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 8, weight: .black))
                                            .foregroundStyle(HercaiTheme.success)
                                    } else {
                                        Text(item.num)
                                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(isCurrent ? .white : HercaiTheme.textMuted)
                                    }
                                }

                                if !isLast {
                                    Rectangle()
                                        .fill(isDone ? HercaiTheme.success.opacity(0.42) : Color.white.opacity(0.08))
                                        .frame(width: 1.2, height: 19)
                                }
                            }

                            HStack(spacing: 4) {
                                Text(L(item.title))
                                    .font(.system(size: 11.5, weight: isCurrent ? .bold : .medium))
                                    .foregroundStyle(isCurrent ? .white : (isDone ? HercaiTheme.textPrimary : HercaiTheme.textMuted))
                                    .lineLimit(1)

                                Spacer(minLength: 2)

                                sidebarBadge(for: item)
                            }
                            .frame(height: 20)
                        }
                        .padding(.horizontal, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
            .animation(.easeOut(duration: 0.20), value: step)

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 7) {
                if activeDownloadsCount > 0 {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini).scaleEffect(0.70)
                        Text("\(activeDownloadsCount) \(L("İndiriliyor"))")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(HercaiTheme.redBright)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red.opacity(0.14)))
                }

                Button {
                    onComplete()
                } label: {
                    Text(L("Atla"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HercaiTheme.textMuted)
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 15)
        }
    }

    @ViewBuilder
    private func sidebarBadge(for item: WizardStep) -> some View {
        switch item {
        case .permissions:
            let p = controller.permissions.status
            let c = [p.accessibility, p.screenRecording, p.microphone].filter { $0 }.count
            Text("\(c)/3")
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(c == 3 ? HercaiTheme.success : HercaiTheme.warning)
        case .speechModel:
            if let active = controller.modelHub.activeASRModel,
               case .downloading(let pct, _) = controller.modelHub.states[active.id] {
                Text("%\(Int(pct * 100))")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(HercaiTheme.redBright)
            }
        case .provider:
            if controller.providers.isConfigured(controller.providers.activeProviderID) {
                Circle().fill(HercaiTheme.success).frame(width: 5, height: 5)
            }
        default:
            EmptyView()
        }
    }

    // MARK: - Minimal Top Bar

    private var stageTopBar: some View {
        HStack {
            Text("\(step.num) / 0\(WizardStep.allCases.count)")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(HercaiTheme.redBright)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(HercaiTheme.red.opacity(0.16)))

            Spacer()

            Button {
                onComplete()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(HercaiTheme.textMuted)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    // MARK: - Stage Router

    private var stageContent: some View {
        ZStack(alignment: .top) {
            switch step {
            case .welcome:
                chapterWelcome.id(WizardStep.welcome).transition(stageTransition)
            case .permissions:
                chapterPermissions.id(WizardStep.permissions).transition(stageTransition)
            case .speechModel:
                chapterSpeechModel.id(WizardStep.speechModel).transition(stageTransition)
            case .voiceOutput:
                chapterVoiceOutput.id(WizardStep.voiceOutput).transition(stageTransition)
            case .provider:
                chapterProvider.id(WizardStep.provider).transition(stageTransition)
            case .behavior:
                chapterBehavior.id(WizardStep.behavior).transition(stageTransition)
            case .superpowers:
                chapterSuperpowers.id(WizardStep.superpowers).transition(stageTransition)
            case .ready:
                chapterReady.id(WizardStep.ready).transition(stageTransition)
            }
        }
        .clipped()
    }

    // MARK: - 01 · Tanışma

    private var chapterWelcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            WelcomeMorphingMacVignette(
                isIsland: controller.presentationMode == .dynamicIsland,
                languageCode: controller.preferredLanguage,
                borderCol: borderCol
            )
            .frame(height: 142)

            Text(L(WizardStep.welcome.headline))
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            LanguageSelectMenuButton(
                options: HercaiL10n.supportedLanguages.map { ($0.code, $0.flag, $0.nativeName) },
                selectedCode: controller.preferredLanguage
            ) { chosen in
                controller.preferredLanguage = chosen
            }

            HStack(spacing: 9) {
                compactPresentationPill(mode: .trayMenu, icon: "menubar.rectangle")
                compactPresentationPill(mode: .dynamicIsland, icon: "macbook.gen2")
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
    }

    private func compactPresentationPill(mode: HercaiPresentationMode, icon: String) -> some View {
        let active = controller.presentationMode == mode
        return Button {
            withAnimation(.spring(response: 0.44, dampingFraction: 0.84)) {
                controller.presentationMode = mode
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? HercaiTheme.redBright : HercaiTheme.textSecondary)
                Text(mode.localizedTitle(language: controller.preferredLanguage))
                    .font(.system(size: 12.5, weight: active ? .bold : .medium))
                    .foregroundStyle(.white)
                Spacer()
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(active ? HercaiTheme.redBright : HercaiTheme.textMuted.opacity(0.45))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(active ? HercaiTheme.red.opacity(0.15) : cardBg))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(active ? HercaiTheme.redBright.opacity(0.75) : borderCol, lineWidth: active ? 1.1 : 0.8))
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - 02 · İzinler

    private var chapterPermissions: some View {
        let p = controller.permissions.status
        let grantedCount = [p.accessibility, p.screenRecording, p.microphone].filter { $0 }.count

        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.black.opacity(0.46))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.9))

                HStack(spacing: 0) {
                    permissionNodeBadge(icon: "hand.point.up.left.fill", label: L("Erişilebilirlik"), granted: p.accessibility)
                    connectorLine(lit: p.accessibility && p.screenRecording)
                    permissionNodeBadge(icon: "rectangle.dashed.badge.record", label: L("Ekran Kaydı"), granted: p.screenRecording)
                    connectorLine(lit: p.screenRecording && p.microphone)
                    permissionNodeBadge(icon: "mic.fill", label: L("Mikrofon"), granted: p.microphone)
                }
                .padding(.horizontal, 24)
            }
            .frame(height: 82)

            HStack {
                Text(L(WizardStep.permissions.headline))
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                Text("\(grantedCount)/3")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(grantedCount == 3 ? HercaiTheme.success : HercaiTheme.warning)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill((grantedCount == 3 ? HercaiTheme.success : HercaiTheme.warning).opacity(0.15)))
            }

            VStack(spacing: 8) {
                wizardPermissionRow(
                    icon: "hand.point.up.left.fill",
                    title: L("Erişilebilirlik"),
                    tag: L("Tıklama & Yazma"),
                    granted: p.accessibility,
                    secondaryResetAction: p.accessibility ? nil : {
                        onOpenExternalSystemApp()
                        controller.permissions.resetAndRequestAccessibility()
                    }
                ) {
                    onOpenExternalSystemApp()
                    controller.permissions.requestAccessibilityPrompt()
                }

                wizardPermissionRow(
                    icon: "rectangle.dashed.badge.record",
                    title: L("Ekran Kaydı"),
                    tag: L("Ekran Okuma"),
                    granted: p.screenRecording,
                    secondaryResetAction: nil
                ) {
                    onOpenExternalSystemApp()
                    controller.permissions.requestScreenRecording()
                }

                wizardPermissionRow(
                    icon: "mic.fill",
                    title: L("Mikrofon"),
                    tag: L("Sesli Komut"),
                    granted: p.microphone,
                    secondaryResetAction: nil
                ) {
                    onOpenExternalSystemApp()
                    Task { await controller.permissions.requestMicrophone() }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
    }

    private func permissionNodeBadge(icon: String, label: String, granted: Bool) -> some View {
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .fill(granted ? HercaiTheme.success.opacity(0.18) : HercaiTheme.red.opacity(0.14))
                    .frame(width: 36, height: 36)
                    .overlay(Circle().stroke(granted ? HercaiTheme.success : HercaiTheme.redBright.opacity(0.55), lineWidth: 1.25))
                Image(systemName: granted ? "checkmark" : icon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(granted ? HercaiTheme.success : HercaiTheme.redBright)
                    .contentTransition(.symbolEffect(.replace))
            }
            Text(label)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(granted ? .white : HercaiTheme.textMuted)
                .lineLimit(1)
        }
        .frame(width: 88)
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: granted)
    }

    private func connectorLine(lit: Bool) -> some View {
        Rectangle()
            .fill(lit ? HercaiTheme.success.opacity(0.75) : Color.white.opacity(0.12))
            .frame(height: 1.5)
            .padding(.bottom, 16)
            .animation(.easeOut(duration: 0.25), value: lit)
    }

    private func wizardPermissionRow(
        icon: String,
        title: String,
        tag: String,
        granted: Bool,
        secondaryResetAction: (() -> Void)?,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(granted ? HercaiTheme.success.opacity(0.16) : HercaiTheme.red.opacity(0.14))
                    .frame(width: 32, height: 32)
                Image(systemName: granted ? "checkmark.circle.fill" : icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(granted ? HercaiTheme.success : HercaiTheme.redBright)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text(tag)
                    .font(.system(size: 10))
                    .foregroundStyle(HercaiTheme.textMuted)
            }

            Spacer(minLength: 6)

            if granted {
                Text(L("Hazır"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HercaiTheme.success)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(HercaiTheme.success.opacity(0.15)))
            } else {
                HStack(spacing: 5) {
                    if let reset = secondaryResetAction {
                        Button(action: reset) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(HercaiTheme.textSecondary)
                                .frame(width: 24, height: 24)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07)))
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .help(L("Erişilebilirlik iznini sıfırla"))
                    }
                    Button(action: action) {
                        Text(L("İzin Ver"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(HercaiTheme.red))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(granted ? HercaiTheme.success.opacity(0.05) : cardBg))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(granted ? HercaiTheme.success.opacity(0.32) : borderCol, lineWidth: 0.85))
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: granted)
    }

    // MARK: - 03 · Ses Algılama & Model İndirme

    private var chapterSpeechModel: some View {
        let asrModels = controller.modelHub.models(for: .asr)
        let activeASR = controller.modelHub.activeASRModel
        let runtimeNotice = controller.activeASRRuntimeNotice()

        return VStack(alignment: .leading, spacing: 10) {
            SpeechDecoderAnimatedVignette(
                activeModelName: activeASR?.name ?? "macOS STT",
                isInstalled: activeASR.map { controller.modelHub.states[$0.id]?.isInstalled == true } ?? true,
                languageCode: controller.preferredLanguage,
                borderCol: borderCol
            )
            .frame(height: 64)

            Text(L(WizardStep.speechModel.headline))
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            if let notice = runtimeNotice, notice.installCommand != nil {
                HStack(spacing: 8) {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(HercaiTheme.warning)
                    Text(notice.text)
                        .font(.system(size: 10))
                        .foregroundStyle(HercaiTheme.warning)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        if let cmd = notice.installCommand {
                            onOpenExternalSystemApp()
                            controller.openTerminalLogin(command: cmd)
                        }
                    } label: {
                        Text(notice.buttonTitle)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(HercaiTheme.red))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(HercaiTheme.warning.opacity(0.11)))
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(asrModels) { model in
                        compactModelDownloadRow(model)
                    }
                }
                .padding(.vertical, 1)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 22)
    }

    private func compactModelDownloadRow(_ model: ModelDescriptor) -> some View {
        let isSelected = (model.role == .asr ? controller.modelHub.selectedASRModelID : controller.modelHub.selectedOmniModelID) == model.id
        let state = controller.modelHub.states[model.id] ?? .notInstalled
        let compat = controller.modelHub.compatibility(for: model)
        let logo = HercaiBrandAssets.modelLogo(for: model.id, provider: nil)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? HercaiTheme.red.opacity(0.18) : Color.white.opacity(0.06))
                        .frame(width: 28, height: 28)
                    if let logo {
                        Image(nsImage: logo)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 16, height: 16)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    } else {
                        Image(systemName: model.runtime == .appleSpeech ? "waveform" : "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isSelected ? HercaiTheme.redBright : HercaiTheme.textSecondary)
                    }
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(model.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if model.isDefault {
                            Text("★")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(HercaiTheme.warning)
                        }
                    }

                    HStack(spacing: 5) {
                        Text(model.estimatedDiskGB == 0 ? L("Yerleşik") : String(format: "%.2f GB", model.estimatedDiskGB))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(HercaiTheme.textMuted)
                        if compat != .recommended {
                            Text("· \(compat.badgeText)")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(HercaiTheme.warning)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 6)

                modelDownloadActionControl(model: model, state: state)
            }

            if case .downloading(let progress, _) = state {
                HStack(spacing: 8) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule()
                                .fill(LinearGradient(colors: [HercaiTheme.red, HercaiTheme.redBright], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(8, geo.size.width * min(1.0, max(0.02, progress))))
                        }
                    }
                    .frame(height: 4)
                    Text("%\(Int(progress * 100))")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(HercaiTheme.redBright)
                        .frame(width: 34, alignment: .trailing)
                }
            } else if case .failed(let msg) = state {
                Text(msg)
                    .font(.system(size: 9.5))
                    .foregroundStyle(HercaiTheme.redBright)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7.5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isSelected ? HercaiTheme.red.opacity(0.13) : cardBg))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(isSelected ? HercaiTheme.redBright.opacity(0.78) : borderCol, lineWidth: isSelected ? 1.05 : 0.8))
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.16)) {
                controller.modelHub.select(model)
            }
        }
        .pointerCursor()
    }

    @ViewBuilder
    private func modelDownloadActionControl(model: ModelDescriptor, state: ModelDownloadState) -> some View {
        switch state {
        case .installed:
            HStack(spacing: 3.5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                Text(model.runtime.requiresDownload ? L("Kurulu") : L("Hazır"))
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundStyle(HercaiTheme.success)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(HercaiTheme.success.opacity(0.15)))

        case .downloading:
            Button {
                controller.modelHub.cancelDownload(for: model.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .pointerCursor()

        case .notInstalled, .failed:
            Button {
                controller.modelHub.select(model)
                controller.modelHub.download(model)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 10))
                    Text(L("İndir"))
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4.5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red))
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
    }

    // MARK: - 04 · Sesli Yanıt (TTS Studio)

    private var chapterVoiceOutput: some View {
        let activeEngine = controller.ttsSettings.engine
        let voices = controller.availableTTSVoices(for: activeEngine)
        let selectedVoice = controller.ttsSettings.selectedVoiceID(for: activeEngine, language: controller.preferredLanguage)
        let speedOptions: [(Double, String)] = [(0.85, "0.85×"), (1.0, "1.0×"), (1.15, "1.15×"), (1.25, "1.25×")]

        return VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.black.opacity(0.48))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.9))

                HStack(spacing: 11) {
                    VoiceWaveAnimatedMiniBadge(isActive: controller.enableVoiceReply)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(controller.activeTTSSummary())
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(activeEngine.footprintBadge)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(HercaiTheme.textMuted)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 5) {
                        Button {
                            controller.previewTTSVoice()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill").font(.system(size: 9))
                                Text(L("Sesi Dinle")).font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5.5)
                            .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(HercaiTheme.red))
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()

                        Button {
                            controller.stopTTSSpeaking()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(HercaiTheme.textSecondary)
                                .frame(width: 24, height: 24)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()

                        Toggle("", isOn: $controller.enableVoiceReply)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .tint(HercaiTheme.red)
                            .pointerCursor()
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 64)

            HStack {
                Text(L(WizardStep.voiceOutput.headline))
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                HStack(spacing: 2.5) {
                    ForEach(speedOptions, id: \.0) { rate, label in
                        let active = abs(controller.ttsSettings.speechRate - rate) < 0.03
                        Button {
                            controller.ttsSettings.speechRate = rate
                        } label: {
                            Text(label)
                                .font(.system(size: 9, weight: active ? .bold : .medium, design: .monospaced))
                                .foregroundStyle(active ? .white : HercaiTheme.textMuted)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(active ? HercaiTheme.red : Color.white.opacity(0.05)))
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                    }
                }
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 5.5) {
                        ForEach(TTSEngineID.allCases) { eng in
                            let isCurrent = activeEngine == eng
                            let toolReady = !eng.requiresLocalToolInstall || SpeechOutputManager.isLocalToolAvailable(for: eng)
                            Button {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    controller.ttsSettings.engine = eng
                                }
                            } label: {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(isCurrent ? HercaiTheme.redBright : (toolReady ? HercaiTheme.success.opacity(0.65) : HercaiTheme.warning.opacity(0.65)))
                                        .frame(width: 5.5, height: 5.5)
                                    Text(eng.shortName)
                                        .font(.system(size: 11, weight: isCurrent ? .bold : .medium))
                                        .foregroundStyle(isCurrent ? .white : HercaiTheme.textPrimary)
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Text(eng.footprintBadge.split(separator: "·").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? "")
                                        .font(.system(size: 8.5, design: .monospaced))
                                        .foregroundStyle(HercaiTheme.textMuted)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6.5)
                                .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(isCurrent ? HercaiTheme.red.opacity(0.16) : cardBg))
                                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).stroke(isCurrent ? HercaiTheme.redBright.opacity(0.75) : borderCol, lineWidth: isCurrent ? 1.05 : 0.8))
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }

                    if activeEngine.requiresLocalToolInstall {
                        let installed = SpeechOutputManager.isLocalToolAvailable(for: activeEngine)
                        if !installed {
                            HStack {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(HercaiTheme.warning)
                                Text("\(activeEngine.shortName) — \(L("Terminal’de Kur"))")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.white)
                                Spacer()
                                Button {
                                    onOpenExternalSystemApp()
                                    controller.installLocalTTSEngine(activeEngine)
                                } label: {
                                    Text(L("Kur"))
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(HercaiTheme.red))
                                }
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(cardBg))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(HercaiTheme.warning.opacity(0.35), lineWidth: 0.8))
                        }
                    } else if activeEngine.requiresAPIKey {
                        HStack(spacing: 6) {
                            SecureField(activeEngine == .openAITTS ? "OpenAI API Key..." : "xi-api-key...", text: Binding(
                                get: { controller.ttsSettings.apiKey(for: activeEngine) },
                                set: { controller.ttsSettings.setAPIKey($0, for: activeEngine) }
                            ))
                            .textFieldStyle(.plain)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                            .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(Color.white.opacity(0.06)))
                            .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).stroke(borderCol, lineWidth: 0.8))

                            Button(L("Yapıştır")) {
                                if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                                    controller.ttsSettings.setAPIKey(clip, for: activeEngine)
                                }
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 5.5)
                            .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(Color.white.opacity(0.10)))
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 5.5) {
                        ForEach(voices.prefix(4)) { voice in
                            let isChosen = selectedVoice == voice.id
                            Button {
                                controller.ttsSettings.setVoiceID(voice.id, for: activeEngine)
                            } label: {
                                HStack(spacing: 5.5) {
                                    Image(systemName: isChosen ? "speaker.wave.2.fill" : "waveform")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(isChosen ? HercaiTheme.redBright : HercaiTheme.textMuted)
                                    Text(voice.name)
                                        .font(.system(size: 10.5, weight: isChosen ? .semibold : .regular))
                                        .foregroundStyle(isChosen ? .white : HercaiTheme.textPrimary)
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Text(voice.tag)
                                        .font(.system(size: 8.5))
                                        .foregroundStyle(HercaiTheme.textMuted)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isChosen ? Color.white.opacity(0.09) : cardBg))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(isChosen ? HercaiTheme.redBright.opacity(0.65) : borderCol, lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }
                }
                .padding(.vertical, 1)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 22)
    }

    // MARK: - 05 · Akıl Motoru

    private var chapterProvider: some View {
        let featured: [ProviderID] = [
            .codexCLI, .claudeCLI, .antigravityCLI,
            .cerebras, .groq, .gemini,
            .openRouter, .openAI, .anthropic,
            .ollama, .localLlama
        ]
        let manager = controller.providers
        let cfg = manager.settings(for: selectedProvider)
        let isCLI = (selectedProvider == .codexCLI || selectedProvider == .claudeCLI || selectedProvider == .antigravityCLI)
        let localOmniModels = controller.modelHub.models(for: .omni).filter { $0.runtime == .llamaCpp || $0.runtime == .mlx }

        return VStack(alignment: .leading, spacing: 10) {
            NeuralPipelineAnimatedVignette(
                provider: selectedProvider,
                isReady: manager.isConfigured(selectedProvider),
                languageCode: controller.preferredLanguage,
                borderCol: borderCol
            )
            .frame(height: 62)

            Text(L(WizardStep.provider.headline))
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(featured) { pid in
                    let isSelected = selectedProvider == pid
                    let isReady = manager.isConfigured(pid)
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            selectedProvider = pid
                            controller.selectProvider(pid)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if let logo = HercaiBrandAssets.providerLogo(for: pid) {
                                Image(nsImage: logo)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 14, height: 14)
                                    .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                            } else {
                                Image(systemName: pid.symbolName)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(isSelected ? .white : HercaiTheme.textSecondary)
                                    .frame(width: 14, height: 14)
                            }
                            Text(pid.shortName)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .white : HercaiTheme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            if isReady {
                                Circle().fill(HercaiTheme.success).frame(width: 5, height: 5)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6.5)
                        .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(isSelected ? HercaiTheme.red.opacity(0.18) : cardBg))
                        .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).stroke(isSelected ? HercaiTheme.redBright.opacity(0.8) : borderCol, lineWidth: isSelected ? 1.05 : 0.8))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                if isCLI {
                    let installed = manager.isConfigured(selectedProvider)
                    HStack {
                        HStack(spacing: 6) {
                            Circle().fill(installed ? HercaiTheme.success : HercaiTheme.warning).frame(width: 6, height: 6)
                            Text(installed ? L("CLI Oturumu Hazır") : L("CLI Girişi Gerekli"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            Toggle(L("Aboneliklerde Sıcak Oturum"), isOn: $controller.useWarmSubscriptionSessions)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .font(.system(size: 10))
                                .foregroundStyle(HercaiTheme.textMuted)
                                .tint(HercaiTheme.red)
                                .pointerCursor()

                            Button {
                                let cmd: String
                                switch selectedProvider {
                                case .codexCLI: cmd = "codex login"
                                case .claudeCLI: cmd = "claude login"
                                case .antigravityCLI: cmd = "agy login"
                                default: cmd = ""
                                }
                                if !cmd.isEmpty {
                                    onOpenExternalSystemApp()
                                    controller.openTerminalLogin(command: cmd)
                                }
                            } label: {
                                Text(L("Giriş"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4.5)
                                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red))
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }
                } else if selectedProvider.requiresAPIKey {
                    HStack(spacing: 6) {
                        SecureField("\(selectedProvider.shortName) API Key...", text: Binding(
                            get: { manager.settings(for: selectedProvider).apiKey },
                            set: { val in manager.update(selectedProvider) { $0.apiKey = val } }
                        ))
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(Color.white.opacity(0.06)))
                        .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).stroke(borderCol, lineWidth: 0.8))

                        Button(L("Yapıştır")) {
                            if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !clip.isEmpty {
                                manager.update(selectedProvider) { $0.apiKey = clip }
                            }
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(Color.white.opacity(0.10)))
                        .buttonStyle(.plain)
                        .pointerCursor()
                    }
                } else if selectedProvider == .localLlama {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 5) {
                            ForEach(localOmniModels.prefix(2)) { model in
                                compactModelDownloadRow(model)
                            }
                        }
                        .background(HideEnclosingScrollbars())
                    }
                    .frame(maxHeight: 96)
                    .scrollIndicators(.hidden)
                } else {
                    HStack {
                        Text("\(selectedProvider.shortName) · \(cfg.modelID)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(HercaiTheme.textSecondary)
                        Spacer()
                        Text(L("Hazır"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(HercaiTheme.success)
                    }
                }
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(cardBg))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(borderCol, lineWidth: 0.8))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
    }

    // MARK: - 06 · Kontrol Sende

    private var chapterBehavior: some View {
        let mode = controller.permissionMode

        return VStack(alignment: .leading, spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.black.opacity(0.46))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.9))

                HStack(spacing: 12) {
                    Image(systemName: "cursorarrow.motionlines")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(mode == .turbo ? HercaiTheme.redBright : (mode == .requestReview ? HercaiTheme.warning : HercaiTheme.success))

                    if mode == .requestReview {
                        HStack(spacing: 9) {
                            Text(L("Onaylıyor musun?"))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                            HStack(spacing: 4) {
                                Text(L("Reddet"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.75))
                                    .padding(.horizontal, 7).padding(.vertical, 3.5)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.10)))
                                Text(L("Onayla"))
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7).padding(.vertical, 3.5)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(HercaiTheme.success))
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(red: 0.10, green: 0.11, blue: 0.13)))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(HercaiTheme.warning.opacity(0.65), lineWidth: 1))
                    } else if mode == .auto {
                        HStack(spacing: 7) {
                            Image(systemName: "shield.checkered")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(HercaiTheme.success)
                            Text(L("Riskli hamlede sor"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    } else {
                        HStack(spacing: 7) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(HercaiTheme.redBright)
                            Text(L("Anında çalıştır"))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .animation(.spring(response: 0.30, dampingFraction: 0.84), value: mode)
            }
            .frame(height: 68)

            Text(L(WizardStep.behavior.headline))
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            VStack(spacing: 2.5) {
                ForEach(ExecutionPermissionMode.allCases) { item in
                    let selected = controller.permissionMode == item
                    let shortCaption: String = {
                        switch item {
                        case .requestReview: return L("Her hamlede sor")
                        case .auto: return L("Riskli hamlede sor")
                        case .turbo: return L("Anında çalıştır")
                        }
                    }()
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            controller.permissionMode = item
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.symbolName)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(selected ? (item == .turbo ? HercaiTheme.redBright : .white) : HercaiTheme.textMuted)
                                .frame(width: 18)

                            Text(L(item.title))
                                .font(.system(size: 12, weight: selected ? .bold : .medium))
                                .foregroundStyle(.white)

                            Text(shortCaption)
                                .font(.system(size: 10.5))
                                .foregroundStyle(HercaiTheme.textMuted)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(item == .turbo ? HercaiTheme.redBright : HercaiTheme.success)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8.5)
                        .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(selected ? Color.white.opacity(0.085) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(cardBg))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(borderCol, lineWidth: 0.8))

            HStack(spacing: 8) {
                compactMiniToggle(icon: "cursorarrow.click.2", title: L("Fare ile Devral"), isOn: $controller.instantMouseTakeover)
                compactMiniToggle(icon: "speaker.slash.fill", title: L("Yankı Engelleme"), isOn: $controller.enableSpeakerEchoCancellation)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
    }

    private func compactMiniToggle(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(HercaiTheme.textSecondary)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 2)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(HercaiTheme.red)
                .pointerCursor()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(cardBg))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(borderCol, lineWidth: 0.8))
    }

    // MARK: - 07 · Gizli Güçler

    private var chapterSuperpowers: some View {
        VStack(alignment: .leading, spacing: 11) {
            SuperpowerAnimatedVignette(
                tabIndex: superpowerTab.rawValue,
                protectedAppsCount: controller.privacyBlockedApps.count,
                languageCode: controller.preferredLanguage,
                borderCol: borderCol
            )
            .frame(height: 122)

            Text(L(WizardStep.superpowers.headline))
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            HStack(spacing: 7) {
                ForEach(SuperpowerTab.allCases, id: \.rawValue) { tab in
                    let active = superpowerTab == tab
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                            superpowerTab = tab
                        }
                    } label: {
                        HStack(spacing: 5.5) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 11, weight: .semibold))
                            Text(L(tab.title))
                                .font(.system(size: 10.5, weight: active ? .bold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 9.5, style: .continuous).fill(active ? HercaiTheme.red.opacity(0.20) : cardBg))
                        .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).stroke(active ? HercaiTheme.redBright.opacity(0.8) : borderCol, lineWidth: active ? 1.05 : 0.8))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L(superpowerTab.caption))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineSpacing(1.8)
                    .fixedSize(horizontal: false, vertical: true)

                if superpowerTab == .pushToTalk {
                    HStack(spacing: 7) {
                        compactMiniToggle(icon: "option", title: L("Bas-Konuş"), isOn: $controller.enablePushToTalkDictation)
                        compactMiniToggle(icon: "text.cursor", title: L("Option ile Yazı Dikte Et"), isOn: $controller.optionHoldDictatesText)
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(cardBg))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(borderCol, lineWidth: 0.8))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
    }

    // MARK: - 08 · Sahne Senin

    private var chapterReady: some View {
        let p = controller.permissions.status
        let permCount = [p.accessibility, p.screenRecording, p.microphone].filter { $0 }.count
        let asrName: String = {
            guard let m = controller.modelHub.activeASRModel else { return "macOS STT" }
            if m.runtime == .appleSpeech { return "macOS STT" }
            if case .downloading(let pct, _) = controller.modelHub.states[m.id] {
                return "\(m.name.split(separator: " ").first.map(String.init) ?? "ASR") · %\(Int(pct * 100))"
            }
            return m.name.replacingOccurrences(of: " (MLX 6-bit)", with: "").replacingOccurrences(of: " (MLX 4-bit)", with: "")
        }()

        return VStack(alignment: .leading, spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [HercaiTheme.success.opacity(0.14), Color.black.opacity(0.45), HercaiTheme.red.opacity(0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(HercaiTheme.success.opacity(0.36), lineWidth: 0.9))

                HStack(spacing: 12) {
                    HercaiMascotView(mood: .happy, size: 54, showShadow: false)
                        .scaleEffect(celebrationPop)

                    Text(L(WizardStep.ready.headline))
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
            }
            .frame(height: 68)
            .onAppear {
                celebrationPop = 0.78
                withAnimation(.spring(response: 0.42, dampingFraction: 0.64)) {
                    celebrationPop = 1.0
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)], spacing: 7) {
                summaryChip(icon: "checkmark.shield.fill", label: L("İzinler"), value: "\(permCount)/3", accent: permCount == 3 ? HercaiTheme.success : HercaiTheme.warning, target: .permissions)
                summaryChip(icon: "waveform", label: L("Ses Algılama"), value: asrName, accent: .white, target: .speechModel)
                summaryChip(icon: "speaker.wave.2.fill", label: L("Sesli Yanıt"), value: controller.activeTTSSummary(), accent: .white, target: .voiceOutput)
                summaryChip(icon: "cpu", label: L("Akıl Motoru"), value: controller.providers.activeProviderID.shortName, accent: .white, target: .provider)
                summaryChip(icon: controller.permissionMode.symbolName, label: L("Güvenlik"), value: L(controller.permissionMode.title), accent: controller.permissionMode == .turbo ? HercaiTheme.redBright : .white, target: .behavior)
                summaryChip(icon: "macbook.gen2", label: L("Görünüm"), value: controller.presentationMode.localizedTitle(language: controller.preferredLanguage), accent: .white, target: .welcome)
            }

            HStack(spacing: 7) {
                shortcutPill(keys: controller.shortcutSettings.askHercai.displayString, label: L("Sor"))
                shortcutPill(keys: controller.shortcutSettings.toggleListening.displayString, label: L("Dinliyor"))
                shortcutPill(keys: controller.shortcutSettings.pushToTalkModifier.shortLabel, label: L("Konuş"))
                shortcutPill(keys: controller.shortcutSettings.emergencyStop.displayString, label: L("Dur"))
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
    }

    private func summaryChip(icon: String, label: String, value: String, accent: Color, target: WizardStep) -> some View {
        Button {
            navigate(to: target)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(HercaiTheme.textMuted)
                    Text(value)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(HercaiTheme.textMuted.opacity(0.55))
            }
            .padding(.horizontal, 9.5)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9.5, style: .continuous).fill(cardBg))
            .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).stroke(borderCol, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private func shortcutPill(keys: String, label: String) -> some View {
        HStack(spacing: 6) {
            Text(keys)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Color.white.opacity(0.09)))
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(HercaiTheme.textMuted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7.5)
        .background(RoundedRectangle(cornerRadius: 9.5, style: .continuous).fill(cardBg))
        .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).stroke(borderCol, lineWidth: 0.8))
    }

    // MARK: - Footer

    private var stageFooter: some View {
        HStack(spacing: 9) {
            if step != .welcome {
                Button {
                    if let prev = WizardStep(rawValue: step.rawValue - 1) {
                        navigate(to: prev)
                    }
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(L("Geri"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(HercaiTheme.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7.5)
                    .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }

            Spacer()

            if step == .ready {
                Button {
                    onComplete()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                        controller.previewOverlayDemo()
                    }
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "cursorarrow.motionlines")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L("Demo"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .pointerCursor()

                Button {
                    onComplete()
                } label: {
                    HStack(spacing: 5.5) {
                        Text(L("Hercai’yi Başlat"))
                            .font(.system(size: 12, weight: .bold))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8.5)
                    .background(RoundedRectangle(cornerRadius: 9.5, style: .continuous).fill(HercaiTheme.red))
                    .shadow(color: HercaiTheme.red.opacity(0.42), radius: 10, y: 2)
                }
                .buttonStyle(.plain)
                .pointerCursor()
            } else {
                Button {
                    if let next = WizardStep(rawValue: step.rawValue + 1) {
                        navigate(to: next)
                    }
                } label: {
                    HStack(spacing: 5.5) {
                        Text(L("Devam Et"))
                            .font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9.5, style: .continuous).fill(HercaiTheme.red))
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .overlay(
            Rectangle()
                .fill(borderCol)
                .frame(height: 0.8),
            alignment: .top
        )
    }

    private func navigate(to target: WizardStep) {
        guard target != step else { return }
        goingForward = target.rawValue > step.rawValue
        withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.26)) {
            step = target
        }
    }
}

// MARK: - Native-Frame-Rate Continuous Dynamic Island Morph + Silky Storytelling Vignettes

/// Standalone lightweight 30fps equalizer bars so outer morph animations stay pure native 60/120Hz SwiftUI springs!
private struct MiniVoiceWaveBars: View {
    let count: Int
    let maxHeight: CGFloat
    let barWidth: CGFloat
    let isActive: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<count, id: \.self) { i in
                    let wave = abs(sin(t * 4.2 + Double(i) * 0.72))
                    let h = isActive ? (4.0 + (maxHeight - 4.0) * wave) : 4.0
                    Capsule()
                        .fill(HercaiTheme.redBright)
                        .frame(width: barWidth, height: h)
                }
            }
            .frame(height: maxHeight)
        }
    }
}

/// Pure native-frame-rate Apple-style continuous morph (NO TimelineView wrapper, NO if/else teardown!):
/// - The top-center black MacBook notch is ONE persistent housing that fluidly morphs between `54×12` and `192×68`.
/// - The top-right Tray Popover is permanently mounted and smoothly glides/fades directly under the red menu icon.
private struct WelcomeMorphingMacVignette: View {
    let isIsland: Bool
    let languageCode: String
    let borderCol: Color

    var body: some View {
        let islandMorph = Animation.spring(response: 0.44, dampingFraction: 0.84)

        ZStack(alignment: .top) {
            // Subtle dark obsidian MacBook wallpaper with smooth ambient spotlight shift
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.085, green: 0.042, blue: 0.062), Color(red: 0.032, green: 0.034, blue: 0.048)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RadialGradient(
                        colors: [HercaiTheme.red.opacity(0.18), Color.clear],
                        center: isIsland ? .top : .topTrailing,
                        startRadius: 6,
                        endRadius: 145
                    )
                    .animation(islandMorph, value: isIsland)
                )

            // Minimal macOS Dock silhouette at bottom center
            VStack {
                Spacer()
                HStack(spacing: 5) {
                    ForEach(0..<6, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.white.opacity(i == 2 ? 0.16 : 0.075))
                            .frame(width: 11, height: 11)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.05)))
                .padding(.bottom, 7)
            }

            // Edge-to-edge macOS Menu Bar at exact y = 0
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(Color.white.opacity(0.24)).frame(width: 5, height: 5)
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.16)).frame(width: 24, height: 3.5)
                }
                .padding(.leading, 12)

                Spacer()

                HStack(spacing: 6) {
                    Circle().fill(Color.white.opacity(0.15)).frame(width: 4.5, height: 4.5)
                    Circle()
                        .fill(isIsland ? Color.white.opacity(0.14) : HercaiTheme.redBright)
                        .frame(width: 6.5, height: 6.5)
                        .shadow(color: isIsland ? .clear : HercaiTheme.redBright, radius: 4)
                        .animation(islandMorph, value: isIsland)
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.15)).frame(width: 18, height: 3.5)
                }
                .padding(.trailing, 12)
            }
            .frame(height: 18)
            .background(Color.white.opacity(0.045))

            // SINGLE PERSISTENT NOTCH ↔ DYNAMIC ISLAND MORPHING HOUSING (fused strictly at y = 0!)
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: isIsland ? 16 : 6,
                    bottomTrailingRadius: isIsland ? 16 : 6,
                    topTrailingRadius: 0
                )
                .fill(Color.black)

                // Expanded Dynamic Island content smoothly unveiled inside the growing black pill
                VStack(spacing: 0) {
                    HStack {
                        HStack(spacing: 4) {
                            Circle().fill(HercaiTheme.redBright).frame(width: 5, height: 5)
                            Text("H")
                                .font(.system(size: 8.5, weight: .black, design: .rounded))
                                .foregroundStyle(.white)
                        }
                        Spacer()
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 7.5))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 18)

                    VStack(spacing: 5) {
                        Text(HercaiL10n.t("“YouTube’u aç”", lang: languageCode))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.92))
                        MiniVoiceWaveBars(count: 9, maxHeight: 15, barWidth: 2.3, isActive: isIsland)
                    }
                    .padding(.top, 5)
                }
                .frame(width: 188, height: 68, alignment: .top)
                .opacity(isIsland ? 1.0 : 0.0)
                .scaleEffect(isIsland ? 1.0 : 0.72, anchor: .top)
            }
            .frame(width: isIsland ? 188 : 54, height: isIsland ? 68 : 13, alignment: .top)
            .clipShape(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: isIsland ? 16 : 6,
                    bottomTrailingRadius: isIsland ? 16 : 6,
                    topTrailingRadius: 0
                )
            )
            .overlay(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: isIsland ? 16 : 6,
                    bottomTrailingRadius: isIsland ? 16 : 6,
                    topTrailingRadius: 0
                )
                .stroke(HercaiTheme.redBright.opacity(isIsland ? 0.42 : 0.0), lineWidth: 0.9)
            )
            .shadow(color: HercaiTheme.red.opacity(isIsland ? 0.26 : 0.0), radius: 14, y: 4)
            .animation(islandMorph, value: isIsland)

            // PERMANENTLY MOUNTED TRAY POPOVER CARD (glides smoothly from top-right red dot!)
            HStack {
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    // Mini upward caret directly beneath the red tray dot
                    TrianglePointer()
                        .fill(Color(red: 0.11, green: 0.12, blue: 0.14))
                        .frame(width: 10, height: 5)
                        .padding(.trailing, 20)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Circle().fill(HercaiTheme.redBright).frame(width: 5, height: 5)
                            RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.75)).frame(width: 44, height: 4)
                            Spacer()
                        }
                        Divider().overlay(Color.white.opacity(0.08))
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.20)).frame(width: 74, height: 4.5)
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.14)).frame(width: 58, height: 4.5)
                        RoundedRectangle(cornerRadius: 2).fill(HercaiTheme.red.opacity(0.65)).frame(width: 50, height: 4.5)
                    }
                    .padding(8.5)
                    .frame(width: 104)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(red: 0.10, green: 0.11, blue: 0.13)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(HercaiTheme.redBright.opacity(0.45), lineWidth: 0.85))
                    .shadow(color: Color.black.opacity(0.55), radius: 10, y: 4)
                }
                .padding(.top, 19)
                .padding(.trailing, 14)
                .opacity(isIsland ? 0.0 : 1.0)
                .scaleEffect(isIsland ? 0.86 : 1.0, anchor: .topTrailing)
                .offset(y: isIsland ? -6 : 0)
                .animation(.spring(response: 0.36, dampingFraction: 0.86), value: isIsland)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(borderCol, lineWidth: 0.9))
    }
}

private struct TrianglePointer: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

private struct SpeechDecoderAnimatedVignette: View {
    let activeModelName: String
    let isInstalled: Bool
    let languageCode: String
    let borderCol: Color

    var body: some View {
        let displayName = activeModelName
            .replacingOccurrences(of: " (MLX 6-bit)", with: "")
            .replacingOccurrences(of: " (MLX 4-bit)", with: "")
            .replacingOccurrences(of: " (Yerleşik)", with: "")

        ZStack {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.black.opacity(0.48))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.9))

            HStack(spacing: 11) {
                MiniVoiceWaveBars(count: 5, maxHeight: 18, barWidth: 2.3, isActive: true)
                    .frame(width: 28)

                Image(systemName: "arrow.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(HercaiTheme.textMuted)

                HStack(spacing: 5.5) {
                    Circle().fill(isInstalled ? HercaiTheme.success : HercaiTheme.warning).frame(width: 5.5, height: 5.5)
                    Text(displayName)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(HercaiTheme.red.opacity(0.18)))
                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).stroke(HercaiTheme.redBright.opacity(0.60), lineWidth: 0.9))

                Image(systemName: "arrow.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(HercaiTheme.textMuted)

                Text(HercaiL10n.t("“YouTube’u aç”", lang: languageCode))
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.07)))
            }
            .padding(.horizontal, 14)
        }
    }
}

private struct VoiceWaveAnimatedMiniBadge: View {
    let isActive: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActive ? HercaiTheme.red.opacity(0.18) : Color.white.opacity(0.06))
                .frame(width: 38, height: 38)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(isActive ? HercaiTheme.redBright.opacity(0.65) : Color.white.opacity(0.10), lineWidth: 1))

            if isActive {
                MiniVoiceWaveBars(count: 4, maxHeight: 16, barWidth: 2.3, isActive: true)
            } else {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HercaiTheme.textMuted)
            }
        }
    }
}

private struct NeuralPipelineAnimatedVignette: View {
    let provider: ProviderID
    let isReady: Bool
    let languageCode: String
    let borderCol: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let pulse = 0.5 + 0.5 * sin(t * 3.0)

            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.black.opacity(0.46))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.9))

                HStack(spacing: 12) {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(HercaiTheme.textSecondary)
                        Text(HercaiL10n.t("Ses · Ekran", lang: languageCode))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .frame(width: 90)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(Color.white.opacity(0.06)))

                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(HercaiTheme.redBright.opacity(0.45 + 0.55 * pulse))

                    HStack(spacing: 6) {
                        if let logo = HercaiBrandAssets.providerLogo(for: provider) {
                            Image(nsImage: logo)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 15, height: 15)
                                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        } else {
                            Image(systemName: provider.symbolName)
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        Text(provider.shortName)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Circle()
                            .fill(isReady ? HercaiTheme.success : HercaiTheme.warning)
                            .frame(width: 5.5, height: 5.5)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(HercaiTheme.red.opacity(0.22)))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(HercaiTheme.redBright.opacity(0.75), lineWidth: 1.0))

                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(HercaiTheme.redBright.opacity(0.45 + 0.55 * (1.0 - pulse)))

                    HStack(spacing: 5) {
                        Image(systemName: "cursorarrow.motionlines")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(HercaiTheme.redBright)
                        Text(HercaiL10n.t("İmleç", lang: languageCode))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .frame(width: 90)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(Color.white.opacity(0.06)))
                }
            }
        }
    }
}

private struct SuperpowerAnimatedVignette: View {
    let tabIndex: Int
    let protectedAppsCount: Int
    let languageCode: String
    let borderCol: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            // Smooth 3.6s 4-beat choreography: glide out -> pause & click ripple -> glide smoothly back
            let cycle = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.6)
            let fanOut: Double = {
                if cycle < 1.0 {
                    let p = cycle / 1.0
                    return 0.5 - 0.5 * cos(p * .pi)
                } else if cycle < 2.2 {
                    return 1.0
                } else if cycle < 3.1 {
                    let p = (cycle - 2.2) / 0.9
                    return 0.5 + 0.5 * cos(p * .pi)
                } else {
                    return 0.0
                }
            }()
            let clickPhase: Double = (cycle >= 1.15 && cycle < 1.85) ? ((cycle - 1.15) / 0.70) : 0.0

            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.black.opacity(0.52))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.9))

                if tabIndex == 0 {
                    ZStack {
                        HStack(spacing: 26) {
                            miniTargetBox(label: HercaiL10n.t("Dinle", lang: languageCode), color: Color(red: 0.25, green: 0.68, blue: 1.0), lit: fanOut < 0.35, ripple: 0)
                            miniTargetBox(label: HercaiL10n.t("Tıkla", lang: languageCode), color: HercaiTheme.redBright, lit: fanOut >= 0.35 && fanOut < 0.85, ripple: clickPhase)
                            miniTargetBox(label: HercaiL10n.t("Tamam", lang: languageCode), color: HercaiTheme.success, lit: fanOut >= 0.85, ripple: 0)
                        }

                        miniCursorNode(badge: "H", color: fanOut >= 0.85 ? HercaiTheme.success : HercaiTheme.redBright)
                            .offset(x: -108 + 216 * fanOut, y: 18 - 10 * sin(fanOut * .pi))
                    }
                } else if tabIndex == 1 {
                    HStack(spacing: 16) {
                        Text("⌥ Option")
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8.5)
                            .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(HercaiTheme.red.opacity(0.20 + 0.22 * fanOut)))
                            .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).stroke(HercaiTheme.redBright, lineWidth: 1.15))
                            .scaleEffect(1.0 - 0.04 * fanOut)

                        MiniVoiceWaveBars(count: 8, maxHeight: 28, barWidth: 2.8, isActive: true)

                        Text(HercaiL10n.t("“Notlar’ı aç”", lang: languageCode))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7.5)
                            .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(Color.white.opacity(0.07)))
                    }
                } else {
                    HStack(spacing: 28) {
                        VStack(spacing: 5) {
                            ZStack {
                                Circle().fill(HercaiTheme.success.opacity(0.16)).frame(width: 44, height: 44)
                                    .overlay(Circle().stroke(HercaiTheme.success.opacity(0.7), lineWidth: 1.2))
                                Image(systemName: "lock.shield.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(HercaiTheme.success)
                            }
                            Text("\(protectedAppsCount) App")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HercaiTheme.success)
                        }

                        Rectangle().fill(Color.white.opacity(0.10)).frame(width: 1, height: 50)

                        VStack(spacing: 5) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.white.opacity(0.05))
                                    .frame(width: 98, height: 44)
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(HercaiTheme.redBright.opacity(0.45), lineWidth: 0.9))
                                HStack(spacing: 6) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(HercaiTheme.redBright)
                                    Text(HercaiL10n.t("Sabah", lang: languageCode))
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.white.opacity(0.92))
                                }
                            }
                            Text(HercaiL10n.t("1 Kelime → 3 Adım", lang: languageCode))
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.82))
                        }
                    }
                }
            }
        }
    }

    private func miniTargetBox(label: String, color: Color, lit: Bool, ripple: Double) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(lit ? color.opacity(0.16) : Color.white.opacity(0.04))
                .frame(width: 82, height: 48)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(lit ? color.opacity(0.85) : Color.white.opacity(0.10), lineWidth: 1))
                .overlay(
                    Text(label)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(lit ? color : HercaiTheme.textMuted)
                )

            if ripple > 0 {
                Circle()
                    .stroke(color.opacity(max(0, 1.0 - ripple)), lineWidth: 1.5)
                    .frame(width: 18 + 36 * ripple, height: 18 + 36 * ripple)
            }
        }
    }

    private func miniCursorNode(badge: String, color: Color) -> some View {
        HStack(spacing: 2.5) {
            Image(systemName: "cursorarrow.fill")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(color)
            Text(badge)
                .font(.system(size: 8, weight: .black, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(color))
        }
    }
}
