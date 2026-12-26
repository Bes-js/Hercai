import SwiftUI
import AppKit
import HercaiCore
import HercaiModels
import HercaiCapture

enum TrayRoute: Equatable {
    case home
    case providers
    case providerDetail(ProviderID)
    case settings
    case models
    case routines
    case privacy
    case dualRouter
    case shortcutsMCP
    case skills
    case ttsSettings
    case shortcuts
    case onboarding

    /// Compact tailored width eliminates horizontal bloat and prevents jitter during slide transitions.
    static let uniformWidth: CGFloat = 256

    func preferredSize(missingPermissions: Bool, isBusy: Bool) -> NSSize {
        // Exact pixel-matched height: 8pt arrow + 222pt home content = 230pt (zero bottom clip, zero extra space)
        switch self {
        case .home:
            var h: CGFloat = 230
            if missingPermissions { h += 33 }
            if isBusy { h += 31 }
            return NSSize(width: Self.uniformWidth, height: h)
        case .onboarding:
            return NSSize(width: Self.uniformWidth, height: 400)
        case .shortcuts:
            return NSSize(width: Self.uniformWidth, height: 344)
        case .providers, .providerDetail, .settings, .models, .routines, .privacy, .dualRouter, .shortcutsMCP, .skills, .ttsSettings:
            return NSSize(width: Self.uniformWidth, height: 438)
        }
    }
}

/// Unified continuous `rounded-xl` (20pt) popover bubble with a smooth native-style top arrow
/// pointing accurately at the Menu Bar H icon or Dynamic Island gear icon.
struct PopoverBubbleShape: Shape {
    var cornerRadius: CGFloat = 20
    var arrowWidth: CGFloat = 24
    var arrowHeight: CGFloat = 9
    /// Horizontal center of the arrow in local coordinates.
    var arrowCenterX: CGFloat

    var animatableData: CGFloat {
        get { arrowCenterX }
        set { arrowCenterX = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, rect.width * 0.45, (rect.height - arrowHeight) * 0.45)
        let top = rect.minY + arrowHeight
        let bottom = rect.maxY
        let left = rect.minX
        let right = rect.maxX

        let minArrowX = left + r + arrowWidth * 0.5 + 4
        let maxArrowX = right - r - arrowWidth * 0.5 - 4
        let ax = min(max(arrowCenterX, minArrowX), max(minArrowX, maxArrowX))
        let halfA = arrowWidth * 0.5

        var p = Path()
        // Start just after top-left rounded corner
        p.move(to: CGPoint(x: left + r, y: top))
        // Flat edge up to arrow base
        p.addLine(to: CGPoint(x: ax - halfA, y: top))
        // Smooth curved arrow tip
        p.addCurve(
            to: CGPoint(x: ax, y: rect.minY),
            control1: CGPoint(x: ax - halfA * 0.45, y: top),
            control2: CGPoint(x: ax - halfA * 0.25, y: rect.minY)
        )
        p.addCurve(
            to: CGPoint(x: ax + halfA, y: top),
            control1: CGPoint(x: ax + halfA * 0.25, y: rect.minY),
            control2: CGPoint(x: ax + halfA * 0.45, y: top)
        )
        // Top-right edge & rounded corner
        p.addLine(to: CGPoint(x: right - r, y: top))
        p.addQuadCurve(to: CGPoint(x: right, y: top + r), control: CGPoint(x: right, y: top))
        // Right edge & bottom-right corner
        p.addLine(to: CGPoint(x: right, y: bottom - r))
        p.addQuadCurve(to: CGPoint(x: right - r, y: bottom), control: CGPoint(x: right, y: bottom))
        // Bottom edge & bottom-left corner
        p.addLine(to: CGPoint(x: left + r, y: bottom))
        p.addQuadCurve(to: CGPoint(x: left, y: bottom - r), control: CGPoint(x: left, y: bottom))
        // Left edge & top-left corner
        p.addLine(to: CGPoint(x: left, y: top + r))
        p.addQuadCurve(to: CGPoint(x: left + r, y: top), control: CGPoint(x: left, y: top))
        p.closeSubpath()
        return p
    }
}

@MainActor
@Observable
final class TrayRouter {
    var route: TrayRoute = .home
    var isPopping: Bool = false
    /// Horizontal center of the top arrow in popover coordinates (updated dynamically per anchor).
    var arrowCenterX: CGFloat = TrayRoute.uniformWidth * 0.5

    /// Smooth, zero-bounce macOS ease-out curve (same bezier as popover frame resize).
    static let transitionAnimation = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.28)

    func push(_ next: TrayRoute) {
        isPopping = false
        withAnimation(Self.transitionAnimation) {
            route = next
        }
    }

    func pop(to target: TrayRoute = .home) {
        isPopping = true
        withAnimation(Self.transitionAnimation) {
            route = target
        }
    }
}

private struct ParallaxSlideModifier: ViewModifier {
    let offsetX: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .offset(x: offsetX)
            .opacity(opacity)
    }
}

private extension AnyTransition {
    static func parallaxSlide(offsetX: CGFloat) -> AnyTransition {
        .modifier(
            active: ParallaxSlideModifier(offsetX: offsetX, opacity: 0),
            identity: ParallaxSlideModifier(offsetX: 0, opacity: 1)
        )
    }
}

/// Unified OpenSky-style macOS Tray Popover for Hercai.
/// Every screen shares the exact same flat obsidian canvas, hairline dividers,
/// borderless hover rows, hidden scrollbars, and subtle left-right slide transitions.
struct TrayPopoverView: View {
    @Bindable var controller: AppController
    @Bindable var router: TrayRouter
    var onOpenAskBar: () -> Void
    var onOpenSettings: (SettingsTab) -> Void
    var onDismiss: () -> Void
    var onRouteSizeChanged: (NSSize) -> Void

    @State private var revealAPIKey: Bool = false
    @State private var modelSearchQuery: String = ""
    @State private var showAllModels: Bool = false
    @State private var newBlockedAppName: String = ""
    @State private var newRoutineName: String = ""
    @State private var newRoutineTrigger: String = ""
    @State private var newRoutineSteps: String = ""
    @State private var showAddRoutineForm: Bool = false
    @State private var newMCPName: String = ""
    @State private var newMCPCommand: String = ""
    @State private var newMCPArgs: String = ""
    @State private var showAddMCPForm: Bool = false
    @State private var onboardingStep: Int = 0
    @State private var onboardingProvider: ProviderID = .cerebras

    private let providerGroups: [(String, [ProviderID])] = [
        ("ABONELİK", [.codexCLI, .claudeCLI, .antigravityCLI]),
        ("BULUT API", [.openRouter, .groq, .cerebras, .nvidiaNIM, .gemini, .anthropic, .openAI]),
        ("YEREL", [.ollama, .localLlama])
    ]

    private func L(_ key: String) -> String {
        HercaiL10n.t(key, lang: controller.preferredLanguage)
    }

    private var languageOptions: [(code: String, flag: String, name: String)] {
        HercaiL10n.supportedLanguages.map { ($0.code, $0.flag, $0.nativeName) }
    }

    private let asrTabOptions: [(id: String, icon: String, label: String)] = [
        ("apple-system-speech", "waveform", "macOS"),
        ("qwen3-asr-0.6b-mlx", "sparkles", "Qwen3"),
        ("whisper-large-v3-turbo-ggml", "mic.fill", "Whisper")
    ]

    private func presentationIcon(for mode: HercaiPresentationMode) -> String {
        switch mode {
        case .trayMenu: return "menubar.rectangle"
        case .dynamicIsland: return "macbook"
        }
    }

    private var selectedLanguageOption: (code: String, flag: String, name: String) {
        languageOptions.first(where: { $0.code == controller.preferredLanguage }) ?? languageOptions[0]
    }

    private var slideTransition: AnyTransition {
        if router.isPopping {
            return .asymmetric(
                insertion: .parallaxSlide(offsetX: -26),
                removal: .parallaxSlide(offsetX: 42)
            )
        } else {
            return .asymmetric(
                insertion: .parallaxSlide(offsetX: 42),
                removal: .parallaxSlide(offsetX: -26)
            )
        }
    }

    private var currentPreferredSize: NSSize {
        router.route.preferredSize(
            missingPermissions: !controller.permissions.status.allGranted,
            isBusy: controller.agentState.isBusy
        )
    }

    var body: some View {
        let bubbleShape = PopoverBubbleShape(
            cornerRadius: 18,
            arrowWidth: 22,
            arrowHeight: 8,
            arrowCenterX: router.arrowCenterX
        )

        ZStack(alignment: .top) {
            switch router.route {
            case .home:
                homeMenuView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .providers:
                providersListView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .providerDetail(let pid):
                providerDetailView(for: pid)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .settings:
                settingsAndPermissionsView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .models:
                localModelsView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .routines:
                routinesView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .privacy:
                privacyBlacklistView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .dualRouter:
                dualRouterView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .shortcutsMCP:
                shortcutsMCPView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .skills:
                skillsView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .ttsSettings:
                ttsSettingsView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .shortcuts:
                shortcutsSettingsView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            case .onboarding:
                onboardingView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(slideTransition)
            }
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.088, green: 0.092, blue: 0.106),
                        Color(red: 0.056, green: 0.059, blue: 0.070)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                RadialGradient(
                    colors: [
                        HercaiTheme.red.opacity(0.11),
                        Color.clear
                    ],
                    center: .top,
                    startRadius: 2,
                    endRadius: 118
                )
            }
        )
        .clipShape(bubbleShape)
        .overlay(
            bubbleShape
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.22),
                            Color.white.opacity(0.10),
                            Color.white.opacity(0.07)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.0
                )
                .padding(0.5)
        )
        .preferredColorScheme(.dark)
        .tint(HercaiTheme.red)
        .onChange(of: currentPreferredSize) { _, newSize in
            onRouteSizeChanged(newSize)
        }
        .onAppear {
            controller.permissions.refresh()
            onRouteSizeChanged(currentPreferredSize)
        }
    }

    // MARK: - 1. Root Menu (AAA Flagship Compact macOS Popover)

    private var homeMenuView: some View {
        let missingPerms = !controller.permissions.status.allGranted
        let isBusy = controller.agentState.isBusy
        let isListening = controller.isVoiceListening
        let activeProvider = controller.providers.activeProviderID
        let activeProviderLogo = HercaiBrandAssets.providerLogo(for: activeProvider)

        return VStack(alignment: .leading, spacing: 1.5) {
            // Centered flagship wordmark header
            Group {
                if let wordmark = HercaiBrandAssets.wordmark {
                    Image(nsImage: wordmark)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 18)
                } else {
                    Text("hercai")
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        .foregroundStyle(HercaiTheme.textPrimary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 6)
            .padding(.bottom, 5)

            menuDivider

            if missingPerms {
                OpenSkyMenuRow(
                    title: L("İzinleri tamamla..."),
                    hint: nil,
                    leadingSymbol: "exclamationmark.shield.fill",
                    showChevron: true,
                    isWarningFix: true
                ) {
                    onDismiss()
                    onOpenSettings(.permissions)
                }
                .padding(.bottom, 2)
            }

            if isBusy {
                OpenSkyMenuRow(
                    title: L("Durdur"),
                    keycapHint: controller.shortcutSettings.emergencyStop.displayString,
                    leadingSymbol: "stop.circle.fill",
                    tone: .accent
                ) {
                    onDismiss()
                    controller.emergencyStop(reason: L("Durdur"))
                }
            }

            OpenSkyMenuRow(
                title: L("Hercai’ye Sor"),
                keycapHint: controller.shortcutSettings.askHercai.displayString,
                leadingSymbol: "sparkles",
                useIconWell: true,
                tone: .accent
            ) {
                onDismiss()
                onOpenAskBar()
            }

            OpenSkyMenuRow(
                title: isListening ? L("Dinlemeyi durdur") : L("Dinlemeyi başlat"),
                hint: isListening ? L("Açık") : nil,
                keycapHint: isListening ? nil : controller.shortcutSettings.toggleListening.displayString,
                hintColor: isListening ? HercaiTheme.redBright : nil,
                leadingSymbol: isListening ? "mic.slash.fill" : "mic.fill",
                useIconWell: true,
                isHighlightedState: isListening,
                tone: isListening ? .accent : .standard
            ) {
                onDismiss()
                controller.toggleVoiceListening()
            }

            menuDivider

            OpenSkyMenuRow(
                title: L("Sağlayıcılar"),
                hint: activeProvider.shortName,
                trailingImage: activeProviderLogo,
                leadingSymbol: "cpu",
                showChevron: true
            ) {
                router.push(.providers)
            }

            OpenSkyMenuRow(
                title: L("Ayarlar & İzinler"),
                keycapHint: controller.shortcutSettings.openSettings.displayString,
                leadingSymbol: "slider.horizontal.3",
                showChevron: true
            ) {
                onDismiss()
                onOpenSettings(.general)
            }

            menuDivider

            OpenSkyMenuRow(
                title: L("Hercai’yi Kapat"),
                keycapHint: "⌘ Q",
                leadingSymbol: "power",
                tone: .destructive
            ) {
                controller.shutdown()
                NSApp.terminate(nil)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }

    // MARK: - 2. Chat & AI Trace View (Flat OpenSky Style)

    private var chatDetailView: some View {
        VStack(spacing: 0) {
            subpageHeader(title: L("Sohbet & AI Akışı"), backTarget: .home) {
                HStack(spacing: 8) {
                    Button {
                        controller.showAITraceInChat.toggle()
                    } label: {
                        Text(L("AI Akışı"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(controller.showAITraceInChat ? HercaiTheme.redBright : HercaiTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()

                    if !controller.timeline.isEmpty {
                        Button {
                            controller.clearConversation()
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(HercaiTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .help(L("Geçmişi temizle"))
                    }
                }
            }

            if controller.timeline.isEmpty {
                Spacer()
                VStack(spacing: 16) {
                    HercaiVoiceOrb(
                        isListening: controller.isVoiceListening,
                        isBusy: controller.agentState.isBusy,
                        audioLevel: controller.voiceInputLevel
                    )
                    .scaleEffect(0.86)
                    .onTapGesture { controller.toggleVoiceListening() }
                    .pointerCursor()

                    if controller.isVoiceListening {
                        LiveSpokenTranscriptBox(
                            text: controller.livePartialTranscript,
                            placeholder: controller.requireWakeWord ? L("“Hercai ...” diyerek komut ver") : L("Dinliyorum..."),
                            isSpeechActive: controller.isVoiceSpeechActive
                        )
                    }
                }
                .padding(.horizontal, 12)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            ForEach(controller.timeline) { item in
                                if case .aiExchange = item.kind, !controller.showAITraceInChat {
                                    EmptyView()
                                } else {
                                    TimelineBubbleRow(item: item)
                                        .id(item.id)
                                }
                            }
                            if controller.agentState.isBusy {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(HercaiTheme.redBright)
                                        .frame(width: 6, height: 6)
                                    Text(controller.agentState.localizedTitle(language: controller.preferredLanguage))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(HercaiTheme.textSecondary)
                                }
                                .padding(.leading, 4)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(HideEnclosingScrollbars())
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: controller.timeline.count) { _, _ in
                        if let last = controller.timeline.last {
                            withAnimation(.easeOut(duration: 0.14)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }

            if let pending = controller.pendingApprovalAction {
                VStack(alignment: .leading, spacing: 7) {
                    Text(pending.summary)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(HercaiTheme.warning)
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        Button(L("Reddet")) { controller.resolveApproval(approved: false) }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HercaiTheme.textSecondary)
                            .buttonStyle(.plain)
                            .pointerCursor()
                        Spacer()
                        Button(L("Onayla")) { controller.resolveApproval(approved: true) }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(HercaiTheme.red))
                            .buttonStyle(.plain)
                            .pointerCursor()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 7).fill(HercaiTheme.warning.opacity(0.10)))
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }

            if !controller.timeline.isEmpty && controller.isVoiceListening {
                HStack(spacing: 8) {
                    AnimatedVoiceSpectrum(level: controller.voiceInputLevel, barCount: 7, maxHeight: 16, barWidth: 2.2)
                    Text(controller.livePartialTranscript.isEmpty
                         ? (controller.requireWakeWord ? L("“Hercai ...” bekleniyor") : L("Dinliyorum..."))
                         : controller.livePartialTranscript)
                        .font(.system(size: 11.5))
                        .foregroundStyle(controller.livePartialTranscript.isEmpty ? HercaiTheme.textMuted : HercaiTheme.textPrimary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.045)))
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }

            menuDivider

            // Minimal flat composer
            HStack(spacing: 7) {
                TextField(L("Komut yaz..."), text: $controller.commandInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(HercaiTheme.textPrimary)
                    .onSubmit { controller.submitCommand() }

                Button {
                    controller.toggleVoiceListening()
                } label: {
                    Image(systemName: controller.isVoiceListening ? "mic.fill" : "mic")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(controller.isVoiceListening ? HercaiTheme.redBright : HercaiTheme.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(controller.isVoiceListening ? HercaiTheme.red.opacity(0.16) : Color.clear))
                }
                .buttonStyle(.plain)
                .pointerCursor()

                if controller.agentState.isBusy {
                    Button {
                        controller.emergencyStop(reason: "Durdur")
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(RoundedRectangle(cornerRadius: 6).fill(HercaiTheme.red))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                } else {
                    let canSend = !controller.commandInput.trimmingCharacters(in: .whitespaces).isEmpty
                    Button {
                        controller.submitCommand()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(canSend ? .white : HercaiTheme.textMuted)
                            .frame(width: 24, height: 24)
                            .background(RoundedRectangle(cornerRadius: 6).fill(canSend ? HercaiTheme.red : Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .disabled(!canSend)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
            .padding(.top, 2)
        }
    }

    // MARK: - 3. Providers List View (Exact Home Menu Style)

    private var providersListView: some View {
        let manager = controller.providers

        return VStack(spacing: 0) {
            subpageHeader(title: L("Sağlayıcılar"), backTarget: .home) {
                EmptyView()
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    OpenSkyMenuRow(
                        title: L("Akıllı Yönlendirici"),
                        hint: controller.enableDualModelRouter ? L("Açık") : L("Kapalı"),
                        hintColor: controller.enableDualModelRouter ? HercaiTheme.success : nil,
                        leadingSymbol: "arrow.triangle.branch",
                        showChevron: true
                    ) {
                        router.push(.dualRouter)
                    }
                    .padding(.top, 4)

                    menuDivider

                    ForEach(Array(providerGroups.enumerated()), id: \.element.0) { groupIdx, group in
                        sectionLabel(L(group.0))
                            .padding(.top, groupIdx == 0 ? 4 : 6)

                        ForEach(group.1) { pid in
                            let isActive = manager.activeProviderID == pid
                            let modelID = manager.settings(for: pid).modelID
                            let logo = HercaiBrandAssets.providerLogo(for: pid)

                            OpenSkyMenuRow(
                                title: pid.shortName,
                                hint: isActive ? L("Aktif") : shortModelLabel(modelID),
                                hintColor: isActive ? HercaiTheme.success : nil,
                                leadingImage: logo,
                                leadingSymbol: logo == nil ? "cpu" : nil,
                                showChevron: true
                            ) {
                                revealAPIKey = false
                                modelSearchQuery = ""
                                showAllModels = false
                                router.push(.providerDetail(pid))
                            }
                        }

                        if groupIdx < providerGroups.count - 1 {
                            menuDivider
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - 4. Provider Detail View (Flat OpenSky Style)

    private func providerDetailView(for pid: ProviderID) -> some View {
        let manager = controller.providers
        let isActive = manager.activeProviderID == pid
        let cfg = manager.settings(for: pid)
        let allModels = manager.fetchedModels[pid] ?? pid.presetModels
        let needsSearch = allModels.count >= 15
        let searchTokens = modelSearchQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        let filteredModels: [String] = {
            if searchTokens.isEmpty {
                return allModels
            }
            return allModels.filter { model in
                let lower = model.lowercased()
                return searchTokens.allSatisfy { lower.contains($0) }
            }
        }()
        let displayedModels: [String] = {
            if !searchTokens.isEmpty || showAllModels || filteredModels.count <= 25 {
                return filteredModels
            }
            var slice = Array(filteredModels.prefix(25))
            if !cfg.modelID.isEmpty,
               allModels.contains(cfg.modelID),
               !slice.contains(cfg.modelID) {
                slice.insert(cfg.modelID, at: 0)
            }
            return slice
        }()

        return VStack(spacing: 0) {
            subpageHeader(title: pid.shortName, backTarget: .providers) {
                if isActive {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(HercaiTheme.success)
                            .frame(width: 6.5, height: 6.5)
                        Text(L("Aktif"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HercaiTheme.success)
                    }
                } else {
                    Button(L("Aktif Et")) {
                        controller.selectProvider(pid)
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red))
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if pid.requiresAPIKey {
                        HStack {
                            sectionLabel(L("API ANAHTARI"))
                            Spacer()
                            Button(L("Yapıştır")) {
                                if let pasted = NSPasteboard.general.string(forType: .string)?
                                    .trimmingCharacters(in: .whitespacesAndNewlines),
                                   !pasted.isEmpty {
                                    manager.update(pid) { $0.apiKey = pasted }
                                }
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HercaiTheme.textSecondary)
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .padding(.trailing, 10)
                        }
                        .padding(.top, 4)

                        HStack(spacing: 7) {
                            Group {
                                if revealAPIKey {
                                    TextField(apiKeyPlaceholder(for: pid), text: Binding(
                                        get: { manager.settings(for: pid).apiKey },
                                        set: { val in manager.update(pid) { $0.apiKey = val } }
                                    ))
                                } else {
                                    SecureField(apiKeyPlaceholder(for: pid), text: Binding(
                                        get: { manager.settings(for: pid).apiKey },
                                        set: { val in manager.update(pid) { $0.apiKey = val } }
                                    ))
                                }
                            }
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(HercaiTheme.textPrimary)

                            Button {
                                revealAPIKey.toggle()
                            } label: {
                                Image(systemName: revealAPIKey ? "eye.slash" : "eye")
                                    .font(.system(size: 11))
                                    .foregroundStyle(HercaiTheme.textMuted)
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.045)))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)

                        menuDivider
                    } else if pid == .codexCLI || pid == .claudeCLI || pid == .antigravityCLI {
                        let ready = isProviderReady(pid)
                        let cmd = pid == .codexCLI ? "codex login" : (pid == .claudeCLI ? "claude login" : "agy login")
                        OpenSkyMenuRow(
                            title: ready ? L("CLI Oturumu Hazır") : L("CLI Girişi Gerekli"),
                            hint: L("Giriş"),
                            leadingDot: ready ? HercaiTheme.success : HercaiTheme.redBright
                        ) {
                            controller.openTerminalLogin(command: cmd)
                        }
                        .padding(.top, 4)
                        flatToggleRow(L("Sıcak Oturum (Kalıcı Süreç)"), isOn: $controller.useWarmSubscriptionSessions)
                        menuDivider
                    }

                    HStack {
                        sectionLabel(needsSearch ? "\(L("MODEL")) (\(filteredModels.count))" : L("MODEL"))
                        Spacer()
                        if pid != .codexCLI && pid != .claudeCLI && pid != .antigravityCLI {
                            Button {
                                Task { await manager.fetchAvailableModels(for: pid) }
                            } label: {
                                if manager.fetchingModelsFor == pid {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Text(L("Listeyi Çek"))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(HercaiTheme.textSecondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .padding(.trailing, 10)
                        }
                    }

                    if needsSearch {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(HercaiTheme.textMuted)
                            TextField(L("Model ara..."), text: $modelSearchQuery)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .foregroundStyle(HercaiTheme.textPrimary)
                            if !modelSearchQuery.isEmpty {
                                Button {
                                    modelSearchQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(HercaiTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6.5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
                        .padding(.horizontal, 10)
                        .padding(.bottom, 5)
                    }

                    if displayedModels.isEmpty {
                        Text(L("Eşleşen model bulunamadı"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(HercaiTheme.textMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(displayedModels, id: \.self) { model in
                                let selected = cfg.modelID == model
                                let icon = HercaiBrandAssets.modelLogo(for: model, provider: pid)
                                OpenSkyMenuRow(
                                    title: model,
                                    hint: selected ? "✓" : nil,
                                    hintColor: selected ? HercaiTheme.success : nil,
                                    leadingImage: icon,
                                    leadingSymbol: icon == nil ? "sparkles" : nil,
                                    monospacedTitle: true
                                ) {
                                    manager.update(pid) { $0.modelID = model }
                                }
                            }
                        }

                        if searchTokens.isEmpty && !showAllModels && filteredModels.count > displayedModels.count {
                            OpenSkyMenuRow(
                                title: "\(L("Tümünü göster")) (\(filteredModels.count))",
                                hint: nil,
                                leadingSymbol: "chevron.down.circle"
                            ) {
                                showAllModels = true
                            }
                        }
                    }

                    TextField(L("Özel model ID..."), text: Binding(
                        get: { manager.settings(for: pid).modelID },
                        set: { val in manager.update(pid) { $0.modelID = val } }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(HercaiTheme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.045)))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
                    .padding(.horizontal, 10)
                    .padding(.top, 6)

                    menuDivider

                    HStack {
                        sectionLabel(L("TOKEN LİMİTLERİ"))
                        Spacer()
                        if cfg.maxInputTokens != ProviderSettings.defaultMaxInputTokens
                            || cfg.maxOutputTokens != ProviderSettings.defaultMaxOutputTokens {
                            Button {
                                manager.update(pid) {
                                    $0.maxInputTokens = ProviderSettings.defaultMaxInputTokens
                                    $0.maxOutputTokens = ProviderSettings.defaultMaxOutputTokens
                                }
                            } label: {
                                Text(L("Varsayılan"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(HercaiTheme.textMuted)
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .padding(.trailing, 10)
                            .padding(.top, 5)
                        }
                    }

                    tokenLimitControl(
                        title: L("Giriş Token (Input)"),
                        value: cfg.maxInputTokens,
                        presets: [
                            ("32K", 32_768),
                            ("64K", 65_536),
                            ("128K", 128_000),
                            ("256K", 256_000)
                        ],
                        minValue: 2048,
                        maxValue: 2_000_000
                    ) { newVal in
                        manager.update(pid) { $0.maxInputTokens = newVal }
                    }

                    tokenLimitControl(
                        title: L("Çıkış Token (Output)"),
                        value: cfg.maxOutputTokens,
                        presets: [
                            ("4K", 4_096),
                            ("8K", 8_192),
                            ("16K", 16_384),
                            ("32K", 32_768)
                        ],
                        minValue: 256,
                        maxValue: 131_072
                    ) { newVal in
                        manager.update(pid) { $0.maxOutputTokens = newVal }
                    }

                    menuDivider

                    OpenSkyMenuRow(
                        title: manager.testingProvider == pid ? L("Test ediliyor...") : L("Bağlantıyı Test Et"),
                        hint: manager.testResults[pid].map { $0.hasPrefix("Bağlandı") ? "OK" : L("Hata") },
                        leadingDot: {
                            if let res = manager.testResults[pid] {
                                return res.hasPrefix("Bağlandı") ? HercaiTheme.success : HercaiTheme.redBright
                            }
                            return nil
                        }()
                    ) {
                        guard manager.testingProvider == nil else { return }
                        Task { await manager.testConnection(for: pid) }
                    }

                    if let res = manager.testResults[pid], !res.hasPrefix("Bağlandı") {
                        Text(res)
                            .font(.system(size: 11))
                            .foregroundStyle(HercaiTheme.redBright)
                            .padding(.horizontal, 10)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
    }

    private func tokenLimitControl(
        title: String,
        value: Int,
        presets: [(String, Int)],
        minValue: Int,
        maxValue: Int,
        onChange: @escaping (Int) -> Void
    ) -> some View {
        TokenLimitControlView(
            title: title,
            value: value,
            presets: presets,
            minValue: minValue,
            maxValue: maxValue,
            onChange: onChange
        )
    }

    // MARK: - 5. Settings & Permissions View (Exact Home Menu Style)

    private var settingsAndPermissionsView: some View {
        let p = controller.permissions.status

        return VStack(spacing: 0) {
            subpageHeader(title: L("Ayarlar & İzinler"), backTarget: .home) {
                Button {
                    controller.permissions.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HercaiTheme.textMuted)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help(L("İzin durumunu yenile"))
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    sectionLabel(L("GÖRÜNÜM"))
                        .padding(.top, 4)

                    HStack(spacing: 3) {
                        ForEach(HercaiPresentationMode.allCases, id: \.self) { mode in
                            let active = controller.presentationMode == mode
                            Button {
                                controller.presentationMode = mode
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: presentationIcon(for: mode))
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(mode.localizedTitle(language: controller.preferredLanguage))
                                        .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                }
                                .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? HercaiTheme.red : Color.clear))
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }
                    .padding(2.5)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)

                    menuDivider

                    sectionLabel(L("MACOS İZİNLERİ"))

                    OpenSkyMenuRow(
                        title: L("Erişilebilirlik"),
                        hint: p.accessibility ? L("Aktif") : L("İzin Ver"),
                        leadingDot: p.accessibility ? HercaiTheme.success : HercaiTheme.redBright,
                        showChevron: !p.accessibility
                    ) {
                        controller.permissions.requestAccessibilityPrompt()
                    }

                    OpenSkyMenuRow(
                        title: L("Ekran Kaydı"),
                        hint: p.screenRecording ? L("Aktif") : L("İzin Ver"),
                        leadingDot: p.screenRecording ? HercaiTheme.success : HercaiTheme.redBright,
                        showChevron: !p.screenRecording
                    ) {
                        controller.permissions.requestScreenRecording()
                    }

                    OpenSkyMenuRow(
                        title: L("Mikrofon"),
                        hint: p.microphone ? L("Aktif") : L("İzin Ver"),
                        leadingDot: p.microphone ? HercaiTheme.success : HercaiTheme.redBright,
                        showChevron: !p.microphone
                    ) {
                        Task { await controller.permissions.requestMicrophone() }
                    }

                    if !p.accessibility {
                        OpenSkyMenuRow(
                            title: L("Erişilebilirlik iznini sıfırla"),
                            hint: nil,
                            isWarningFix: true
                        ) {
                            controller.permissions.resetAndRequestAccessibility()
                        }
                    }

                    menuDivider

                    sectionLabel(L("SES VE DİL"))

                    VStack(spacing: 7) {
                        // Iconic 3-tab Speech Engine picker (macOS / Qwen3 / Whisper)
                        HStack(spacing: 3) {
                            ForEach(asrTabOptions, id: \.id) { opt in
                                let current = controller.modelHub.selectedASRModelID
                                let active: Bool = {
                                    if opt.id == "apple-system-speech" { return current == "apple-system-speech" }
                                    if opt.id.contains("qwen") { return current.contains("qwen") }
                                    return current.contains("whisper") || current.contains("voxtral")
                                }()
                                Button {
                                    controller.modelHub.selectedASRModelID = opt.id
                                } label: {
                                    HStack(spacing: 4.5) {
                                        Image(systemName: opt.icon)
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(opt.label)
                                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                                    }
                                    .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5.5)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? HercaiTheme.red : Color.clear))
                                }
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                        }
                        .padding(2.5)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))

                        if let notice = controller.activeASRRuntimeNotice() {
                            HStack(spacing: 6) {
                                Text(notice.text)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(HercaiTheme.warning)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                Button(notice.buttonTitle) {
                                    if let cmd = notice.installCommand {
                                        controller.openTerminalLogin(command: cmd)
                                    } else if let model = controller.modelHub.activeASRModel {
                                        controller.modelHub.download(model)
                                    }
                                }
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(HercaiTheme.red))
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HercaiTheme.warning.opacity(0.10)))
                        }

                        // Flag-equipped native NSMenu Language Select Box
                        LanguageSelectMenuButton(
                            options: languageOptions,
                            selectedCode: controller.preferredLanguage
                        ) { chosenCode in
                            controller.preferredLanguage = chosenCode
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)

                    OpenSkyMenuRow(
                        title: L("Sesli Yanıt (TTS)"),
                        hint: controller.activeTTSSummary(),
                        leadingSymbol: "speaker.wave.2.fill",
                        showChevron: true
                    ) {
                        router.push(.ttsSettings)
                    }
                    .padding(.top, 2)

                    menuDivider

                    sectionLabel(L("DAVRANIŞ"))

                    flatToggleRow(L("Bas-Konuş Komut (Option ⌥)"), isOn: $controller.enablePushToTalkDictation)
                    flatToggleRow(L("Option ile Yazı Dikte Et"), isOn: $controller.optionHoldDictatesText)
                    flatToggleRow(L("Sesli Yanıt (TTS)"), isOn: $controller.enableVoiceReply)
                    flatToggleRow(L("Ekranda Maskot Göster"), isOn: $controller.showDesktopMascot)
                    flatToggleRow(L("Fare ile Anında Devral"), isOn: $controller.instantMouseTakeover)
                    flatToggleRow(L("Hoparlör Yankı Engelleme"), isOn: $controller.enableSpeakerEchoCancellation)
                    flatToggleRow(L("Sadece ‘Hercai’ ile Tetikle"), isOn: $controller.requireWakeWord)
                    flatToggleRow(L("Aboneliklerde Sıcak Oturum"), isOn: $controller.useWarmSubscriptionSessions)
                    flatToggleRow(L("Sıfır-Resim Modu"), isOn: $controller.zeroImageMode)
                    flatToggleRow(L("Sohbette AI Akışı"), isOn: $controller.showAITraceInChat)

                    menuDivider

                    sectionLabel(L("YEREL İZİNLER"))

                    VStack(spacing: 2) {
                        ForEach(ExecutionPermissionMode.allCases) { mode in
                            let selected = controller.permissionMode == mode
                            Button {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    controller.permissionMode = mode
                                }
                            } label: {
                                HStack(alignment: .center, spacing: 10) {
                                    Image(systemName: mode.symbolName)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(
                                            selected
                                                ? (mode == .turbo ? HercaiTheme.redBright : .white)
                                                : HercaiTheme.textMuted
                                        )
                                        .frame(width: 20, alignment: .center)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L(mode.title))
                                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                            .foregroundStyle(selected ? .white : HercaiTheme.textPrimary)

                                        Text(L(mode.subtitle))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(HercaiTheme.textMuted)
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }

                                    Spacer(minLength: 6)

                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(mode == .turbo ? HercaiTheme.redBright : .white)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selected ? Color.white.opacity(0.085) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }
                    .padding(4)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.white.opacity(0.035))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(HercaiTheme.hairBorder, lineWidth: 0.8)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)

                    menuDivider

                    OpenSkyMenuRow(
                        title: L("Kısayollar"),
                        hint: controller.shortcutSettings.toggleListening.displayString,
                        leadingSymbol: "keyboard",
                        showChevron: true
                    ) {
                        router.push(.shortcuts)
                    }

                    OpenSkyMenuRow(
                        title: L("Kestirmeler & MCP"),
                        hint: "\(controller.availableShortcuts.count + controller.mcpServers.count)",
                        leadingSymbol: "bolt.horizontal.fill",
                        showChevron: true
                    ) {
                        router.push(.shortcutsMCP)
                    }

                    OpenSkyMenuRow(
                        title: L("Eklentiler (.hercai)"),
                        hint: "\(controller.skills.skills.filter(\.isEnabled).count)",
                        leadingSymbol: "puzzlepiece.extension.fill",
                        showChevron: true
                    ) {
                        router.push(.skills)
                    }

                    OpenSkyMenuRow(
                        title: L("Rutinler"),
                        hint: "\(controller.routines.count)",
                        leadingSymbol: "repeat",
                        showChevron: true
                    ) {
                        router.push(.routines)
                    }

                    OpenSkyMenuRow(
                        title: L("Gizlilik Kalkanı"),
                        hint: "\(controller.privacyBlockedApps.count)",
                        leadingSymbol: "lock.shield.fill",
                        showChevron: true
                    ) {
                        router.push(.privacy)
                    }

                    OpenSkyMenuRow(
                        title: L("Yerel Modeller"),
                        hint: nil,
                        leadingSymbol: "internaldrive.fill",
                        showChevron: true
                    ) {
                        router.push(.models)
                    }

                    OpenSkyMenuRow(
                        title: L("İmleç & Rehber Testi"),
                        hint: nil,
                        leadingSymbol: "cursorarrow.motionlines"
                    ) {
                        onDismiss()
                        controller.previewOverlayDemo()
                    }

                    OpenSkyMenuRow(
                        title: L("Hızlı Kurulum Rehberi"),
                        hint: nil,
                        leadingSymbol: "wand.and.stars",
                        showChevron: true
                    ) {
                        onDismiss()
                        controller.onOpenOnboardingWizard?()
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - 6. Local Models View (Flat OpenSky Style)

    private var localModelsView: some View {
        VStack(spacing: 0) {
            subpageHeader(title: L("Yerel Modeller"), backTarget: .settings) {
                EmptyView()
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    sectionLabel(L("İNDİRİLEBİLİR MODELLER"))
                        .padding(.top, 4)

                    ForEach(controller.modelHub.models.filter { $0.runtime == .llamaCpp || $0.runtime == .mlx || $0.runtime == .whisperCpp }) { model in
                        let st = controller.modelHub.states[model.id] ?? .notInstalled
                        let statusHint: String = {
                            switch st {
                            case .installed: return L("Kurulu")
                            case .downloading(let progress, _): return "%\(Int(progress * 100))"
                            case .notInstalled, .failed: return "\(String(format: "%.1f", model.estimatedRAMGB)) GB · \(L("İndir"))"
                            }
                        }()
                        let modelIcon = HercaiBrandAssets.modelLogo(for: model.id, provider: nil)
                        OpenSkyMenuRow(
                            title: model.name,
                            hint: statusHint,
                            hintColor: {
                                if case .installed = st { return HercaiTheme.success }
                                if case .downloading = st { return HercaiTheme.redBright }
                                return nil
                            }(),
                            leadingImage: modelIcon,
                            leadingSymbol: modelIcon == nil ? "sparkles" : nil
                        ) {
                            if case .notInstalled = st {
                                controller.modelHub.download(model)
                            } else if case .failed = st {
                                controller.modelHub.download(model)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - 7. Personal Routines View (Flat OpenSky Style)

    private var routinesView: some View {
        VStack(spacing: 0) {
            subpageHeader(title: L("Rutinler"), backTarget: .settings) {
                Button(showAddRoutineForm ? L("Vazgeç") : L("+ Ekle")) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showAddRoutineForm.toggle()
                    }
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(showAddRoutineForm ? HercaiTheme.textSecondary : HercaiTheme.redBright)
                .buttonStyle(.plain)
                .pointerCursor()
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if showAddRoutineForm {
                        VStack(alignment: .leading, spacing: 6) {
                            sectionLabel(L("YENİ RUTİN"))
                            flatInputField(L("Ad (ör. Odak Modu)"), text: $newRoutineName)
                            flatInputField(L("Tetikleyici söz (ör. odak modu)"), text: $newRoutineTrigger)
                            flatInputField(L("Adımlar (virgülle: system:mute, openApp:Notes)"), text: $newRoutineSteps)

                            Button(L("Rutini Kaydet")) {
                                let steps = newRoutineSteps.split(separator: ",").map(String.init)
                                controller.addRoutine(
                                    name: newRoutineName,
                                    triggerPhrase: newRoutineTrigger,
                                    steps: steps
                                )
                                newRoutineName = ""
                                newRoutineTrigger = ""
                                newRoutineSteps = ""
                                showAddRoutineForm = false
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HercaiTheme.red))
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .padding(.horizontal, 10)
                            .padding(.top, 2)
                        }
                        .padding(.bottom, 6)
                        menuDivider
                    }

                    sectionLabel(L("KAYITLI RUTİNLER (TIKLA ÇALIŞTIR)"))
                        .padding(.top, 4)

                    ForEach(controller.routines) { routine in
                        HStack(spacing: 4) {
                            OpenSkyMenuRow(
                                title: routine.name,
                                hint: "“\(routine.triggerPhrase)”",
                                leadingDot: HercaiTheme.redBright
                            ) {
                                onDismiss()
                                controller.runRoutine(routine)
                            }

                            Button {
                                controller.removeRoutine(id: routine.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(HercaiTheme.textMuted)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .help(L("Rutini sil"))
                        }
                    }

                    menuDivider

                    Text(L("Adım örnekleri: openApp:Safari · url:https://... · system:mute · system:volume_set:40"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(HercaiTheme.textMuted)
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - 8. Privacy App Blacklist View (Flat OpenSky Style)

    private var privacyBlacklistView: some View {
        let currentApp = controller.frontmostExternalAppName()

        return VStack(spacing: 0) {
            subpageHeader(title: L("Gizlilik Kalkanı"), backTarget: .settings) {
                EmptyView()
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(L("Listelenen uygulamalar açıkken ekran içeriği ve görüntüsü hiçbir AI modeline gönderilmez."))
                        .font(.system(size: 11))
                        .foregroundStyle(HercaiTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                        .padding(.bottom, 6)

                    if let currentApp,
                       !controller.privacyBlockedApps.contains(where: { $0.caseInsensitiveCompare(currentApp) == .orderedSame }) {
                        OpenSkyMenuRow(
                            title: "+ \(currentApp) (\(L("uygulamasını koru")))",
                            hint: L("Aktif"),
                            leadingDot: HercaiTheme.warning
                        ) {
                            controller.addPrivacyBlockedApp(currentApp)
                        }
                    }

                    HStack(spacing: 6) {
                        TextField(L("Uygulama adı ekle..."), text: $newBlockedAppName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(HercaiTheme.textPrimary)
                            .onSubmit {
                                controller.addPrivacyBlockedApp(newBlockedAppName)
                                newBlockedAppName = ""
                            }

                        Button(L("Ekle")) {
                            controller.addPrivacyBlockedApp(newBlockedAppName)
                            newBlockedAppName = ""
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red))
                        .buttonStyle(.plain)
                        .pointerCursor()
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
                    .padding(.horizontal, 10)
                    .padding(.top, 4)

                    menuDivider

                    sectionLabel(L("KORUNAN UYGULAMALAR"))

                    ForEach(controller.privacyBlockedApps, id: \.self) { appName in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(HercaiTheme.warning)
                                .frame(width: 6.5, height: 6.5)
                            Text(appName)
                                .font(.system(size: 12.5))
                                .foregroundStyle(HercaiTheme.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Button {
                                controller.removePrivacyBlockedApp(appName)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(HercaiTheme.textMuted)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 30)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
    }

    private func flatInputField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(HercaiTheme.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
            .padding(.horizontal, 10)
    }

    // MARK: - 9. Dual-Model Router View (Fast + Smart)

    private var dualRouterView: some View {
        let candidates: [ProviderID] = [.cerebras, .groq, .gemini, .openRouter, .claudeCLI, .anthropic, .codexCLI, .openAI, .antigravityCLI, .nvidiaNIM]

        return VStack(spacing: 0) {
            subpageHeader(title: L("Akıllı Yönlendirici"), backTarget: .providers) {
                EmptyView()
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(L("Basit komutları hızlı modele (~250ms), karmaşık veya görsel işleri otomatik akıllı modele yönlendirir."))
                        .font(.system(size: 11))
                        .foregroundStyle(HercaiTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                        .padding(.bottom, 6)

                    flatToggleRow(L("Çift Model Yönlendirme"), isOn: $controller.enableDualModelRouter)

                    menuDivider

                    sectionLabel(L("HIZLI MODEL (FAST)"))
                    ForEach(candidates) { pid in
                        let selected = controller.fastProviderID == pid
                        OpenSkyMenuRow(
                            title: pid.shortName,
                            hint: selected ? "✓" : nil,
                            hintColor: selected ? HercaiTheme.success : nil,
                            leadingImage: HercaiBrandAssets.providerLogo(for: pid),
                            leadingSymbol: HercaiBrandAssets.providerLogo(for: pid) == nil ? "cpu" : nil
                        ) {
                            controller.fastProviderID = pid
                        }
                    }

                    menuDivider

                    sectionLabel(L("AKILLI MODEL (SMART)"))
                    ForEach(candidates) { pid in
                        let selected = controller.smartProviderID == pid
                        OpenSkyMenuRow(
                            title: pid.shortName,
                            hint: selected ? "✓" : nil,
                            hintColor: selected ? HercaiTheme.success : nil,
                            leadingImage: HercaiBrandAssets.providerLogo(for: pid),
                            leadingSymbol: HercaiBrandAssets.providerLogo(for: pid) == nil ? "cpu" : nil
                        ) {
                            controller.smartProviderID = pid
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - 10. macOS Shortcuts & Local MCP Bridge View

    private var shortcutsMCPView: some View {
        VStack(spacing: 0) {
            subpageHeader(title: L("Kestirmeler & MCP"), backTarget: .settings) {
                Button {
                    Task { await controller.refreshShortcutsAndMCP() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HercaiTheme.textMuted)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help(L("Yenile"))
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        sectionLabel(L("YEREL MCP SUNUCULARI"))
                        Spacer()
                        Button(showAddMCPForm ? L("Vazgeç") : L("+ Ekle")) {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showAddMCPForm.toggle()
                            }
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(showAddMCPForm ? HercaiTheme.textSecondary : HercaiTheme.redBright)
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .padding(.trailing, 10)
                    }
                    .padding(.top, 4)

                    if showAddMCPForm {
                        VStack(alignment: .leading, spacing: 6) {
                            flatInputField(L("Ad (ör. filesystem)"), text: $newMCPName)
                            flatInputField(L("Komut (ör. npx)"), text: $newMCPCommand)
                            flatInputField(L("Argümanlar (ör. -y @modelcontextprotocol/server-filesystem ~)"), text: $newMCPArgs)
                            Button(L("Sunucuyu Ekle")) {
                                controller.addMCPServer(name: newMCPName, command: newMCPCommand, argsText: newMCPArgs)
                                newMCPName = ""
                                newMCPCommand = ""
                                newMCPArgs = ""
                                showAddMCPForm = false
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HercaiTheme.red))
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .padding(.horizontal, 10)
                        }
                        .padding(.bottom, 6)
                    }

                    if controller.mcpServers.isEmpty {
                        Text(L("Henüz MCP sunucusu eklenmedi. Mail, Takvim ve Spotlight yerleşik olarak aktiftir."))
                            .font(.system(size: 11))
                            .foregroundStyle(HercaiTheme.textMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(controller.mcpServers) { server in
                            let toolCount = controller.discoveredMCPTools.filter { $0.serverName == server.name }.count
                            HStack(spacing: 4) {
                                OpenSkyMenuRow(
                                    title: server.name,
                                    hint: server.isEnabled ? "\(toolCount) \(L("araç"))" : L("Kapalı"),
                                    hintColor: server.isEnabled ? HercaiTheme.success : nil,
                                    leadingDot: server.isEnabled ? HercaiTheme.success : HercaiTheme.textMuted.opacity(0.35)
                                ) {
                                    controller.toggleMCPServer(id: server.id)
                                }

                                Button {
                                    controller.removeMCPServer(id: server.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(HercaiTheme.textMuted)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                        }
                    }

                    menuDivider

                    sectionLabel("\(L("MACOS KESTİRMELER")) (\(controller.availableShortcuts.count))")

                    if controller.availableShortcuts.isEmpty {
                        Text(L("Kestirmeler uygulamasında kayıtlı kestirme bulunamadı."))
                            .font(.system(size: 11))
                            .foregroundStyle(HercaiTheme.textMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(Array(controller.availableShortcuts.prefix(15)), id: \.self) { name in
                            OpenSkyMenuRow(
                                title: name,
                                hint: L("Çalıştır"),
                                leadingSymbol: "square.stack.3d.up"
                            ) {
                                onDismiss()
                                controller.runShortcutNow(name)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
            .onAppear {
                Task { await controller.refreshShortcutsAndMCP() }
            }
        }
    }

    // MARK: - 11. Open-Source `.hercai` Skill / Plugin Packs View

    private var skillsView: some View {
        VStack(spacing: 0) {
            subpageHeader(title: L("Eklentiler (.hercai)"), backTarget: .settings) {
                Button(L("+ İçe Aktar")) {
                    controller.skills.presentImportPanel()
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(HercaiTheme.redBright)
                .buttonStyle(.plain)
                .pointerCursor()
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(L("Açık kaynak .hercai eklentileri yeni yetenekler ve sesli rutinler ekler."))
                        .font(.system(size: 11))
                        .foregroundStyle(HercaiTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                        .padding(.bottom, 4)

                    if let status = controller.skills.lastImportStatus {
                        Text(status)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HercaiTheme.success)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 4)
                    }

                    sectionLabel(L("YÜKLÜ EKLENTİLER"))

                    ForEach(controller.skills.skills) { skill in
                        HStack(spacing: 4) {
                            OpenSkyMenuRow(
                                title: skill.name,
                                hint: skill.isEnabled ? L("Açık") : L("Kapalı"),
                                hintColor: skill.isEnabled ? HercaiTheme.success : nil,
                                leadingDot: skill.isEnabled ? HercaiTheme.success : HercaiTheme.textMuted.opacity(0.35)
                            ) {
                                controller.skills.toggleSkill(id: skill.id)
                            }

                            Button {
                                controller.skills.deleteSkill(id: skill.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(HercaiTheme.textMuted)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .help(L("Eklentiyi kaldır"))
                        }
                    }

                    menuDivider

                    OpenSkyMenuRow(
                        title: L("Eklenti Klasörünü Aç"),
                        hint: "Finder",
                        leadingSymbol: "folder"
                    ) {
                        controller.skills.openSkillsFolderInFinder()
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - 11b. Multi-Engine TTS & Voice Selector View

    private var ttsSettingsView: some View {
        let activeEngine = controller.ttsSettings.engine
        let voices = controller.availableTTSVoices(for: activeEngine)
        let selectedVoice = controller.ttsSettings.selectedVoiceID(for: activeEngine, language: controller.preferredLanguage)
        let engineGroups: [(String, [TTSEngineID])] = [
            ("SİSTEM (YERLEŞİK)", [.appleSystem]),
            ("YEREL HAFİF AI (M2)", [.supertonicLocal, .kokoroLocal, .piperLocal]),
            ("3. PARTİ & BULUT", [.edgeNeural, .openAITTS, .elevenLabs])
        ]
        let speedOptions: [(Double, String)] = [(0.85, "0.85×"), (1.0, "1.0×"), (1.15, "1.15×"), (1.25, "1.25×")]

        return VStack(spacing: 0) {
            subpageHeader(title: L("Sesli Yanıt (TTS)"), backTarget: .settings) {
                Button {
                    controller.previewTTSVoice()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9))
                        Text(L("Test Et"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red))
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    flatToggleRow(L("Sesli Yanıt Aktif"), isOn: $controller.enableVoiceReply)
                        .padding(.top, 4)

                    // Speed selector tabs
                    sectionLabel(L("KONUŞMA HIZI"))
                    HStack(spacing: 3) {
                        ForEach(speedOptions, id: \.0) { rate, label in
                            let active = abs(controller.ttsSettings.speechRate - rate) < 0.03
                            Button {
                                controller.ttsSettings.speechRate = rate
                            } label: {
                                Text(label)
                                    .font(.system(size: 11, weight: active ? .semibold : .regular, design: .monospaced))
                                    .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? HercaiTheme.red : Color.clear))
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }
                    .padding(2.5)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)

                    menuDivider

                    // Voice selection for the active engine (language-aware!)
                    HStack {
                        sectionLabel("\(L("SES")) (\(selectedLanguageOption.flag) \(activeEngine.shortName.uppercased()))")
                        Spacer()
                        if activeEngine == .appleSystem {
                            Button(L("Premium İndir")) {
                                controller.openAppleSystemVoicesSettings()
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HercaiTheme.redBright)
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .padding(.trailing, 10)
                        }
                    }

                    ForEach(voices) { voice in
                        let isSelected = selectedVoice == voice.id
                        OpenSkyMenuRow(
                            title: voice.name,
                            hint: isSelected ? "✓ \(voice.tag)" : voice.tag,
                            hintColor: isSelected ? HercaiTheme.success : nil,
                            leadingDot: isSelected ? HercaiTheme.redBright : Color.clear
                        ) {
                            controller.ttsSettings.setVoiceID(voice.id, for: activeEngine)
                        }
                    }

                    // Contextual setup for API / Local 3rd-party engines
                    if activeEngine.requiresAPIKey {
                        menuDivider
                        HStack {
                            sectionLabel("\(activeEngine.shortName.uppercased()) \(L("API ANAHTARI"))")
                            Spacer()
                            Button(L("Yapıştır")) {
                                if let pasted = NSPasteboard.general.string(forType: .string)?
                                    .trimmingCharacters(in: .whitespacesAndNewlines),
                                   !pasted.isEmpty {
                                    controller.ttsSettings.setAPIKey(pasted, for: activeEngine)
                                }
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HercaiTheme.redBright)
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .padding(.trailing, 10)
                        }

                        SecureField(activeEngine == .openAITTS ? L("Boş bırakılırsa OpenAI anahtarı kullanılır") : "xi-api-key...", text: Binding(
                            get: { controller.ttsSettings.apiKey(for: activeEngine) },
                            set: { controller.ttsSettings.setAPIKey($0, for: activeEngine) }
                        ))
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(HercaiTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
                        .padding(.horizontal, 10)
                    } else if activeEngine.requiresLocalToolInstall {
                        let installed = SpeechOutputManager.isLocalToolAvailable(for: activeEngine)
                        menuDivider
                        OpenSkyMenuRow(
                            title: installed ? "\(activeEngine.shortName) \(L("Kurulu"))" : "\(activeEngine.shortName) — \(L("Terminal’de Kur"))",
                            hint: installed ? L("Hazır") : L("1 Tık"),
                            hintColor: installed ? HercaiTheme.success : HercaiTheme.redBright,
                            leadingDot: installed ? HercaiTheme.success : HercaiTheme.warning
                        ) {
                            controller.installLocalTTSEngine(activeEngine)
                        }
                    }

                    if let err = controller.ttsLastError, !err.isEmpty {
                        Text(err)
                            .font(.system(size: 10.5))
                            .foregroundStyle(HercaiTheme.redBright)
                            .padding(.horizontal, 10)
                            .padding(.top, 4)
                    }

                    menuDivider

                    // Engine selector grouped cleanly
                    ForEach(engineGroups, id: \.0) { groupTitle, engines in
                        sectionLabel(L(groupTitle))
                        ForEach(engines) { eng in
                            let isCurrent = activeEngine == eng
                            OpenSkyMenuRow(
                                title: eng.displayName,
                                hint: isCurrent ? L("Aktif") : eng.footprintBadge,
                                hintColor: isCurrent ? HercaiTheme.success : nil,
                                leadingDot: isCurrent ? HercaiTheme.success : HercaiTheme.textMuted.opacity(0.32)
                            ) {
                                controller.ttsSettings.engine = eng
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - 11c. Customizable Keyboard Shortcuts View

    private var shortcutsSettingsView: some View {
        VStack(spacing: 0) {
            subpageHeader(title: L("Kısayollar"), backTarget: .settings) {
                Button(L("Sıfırla")) {
                    controller.resetShortcutsToDefaults()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HercaiTheme.textSecondary)
                .buttonStyle(.plain)
                .pointerCursor()
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    ShortcutRecorderRow(
                        title: L("Hercai’ye Sor"),
                        icon: "sparkles",
                        combo: Binding(
                            get: { controller.shortcutSettings.askHercai },
                            set: { controller.shortcutSettings.askHercai = $0 }
                        ),
                        recordingPrompt: L("Tuşa bas..."),
                        onRecordingChanged: { controller.isRecordingShortcut = $0 }
                    )

                    ShortcutRecorderRow(
                        title: L("Dinlemeyi Başlat"),
                        icon: "mic.fill",
                        combo: Binding(
                            get: { controller.shortcutSettings.toggleListening },
                            set: { controller.shortcutSettings.toggleListening = $0 }
                        ),
                        recordingPrompt: L("Tuşa bas..."),
                        onRecordingChanged: { controller.isRecordingShortcut = $0 }
                    )

                    ShortcutRecorderRow(
                        title: L("Ayarlar & İzinler"),
                        icon: "slider.horizontal.3",
                        combo: Binding(
                            get: { controller.shortcutSettings.openSettings },
                            set: { controller.shortcutSettings.openSettings = $0 }
                        ),
                        recordingPrompt: L("Tuşa bas..."),
                        onRecordingChanged: { controller.isRecordingShortcut = $0 }
                    )

                    ShortcutRecorderRow(
                        title: L("Acil Durdur"),
                        icon: "stop.circle.fill",
                        combo: Binding(
                            get: { controller.shortcutSettings.emergencyStop },
                            set: { controller.shortcutSettings.emergencyStop = $0 }
                        ),
                        recordingPrompt: L("Tuşa bas..."),
                        onRecordingChanged: { controller.isRecordingShortcut = $0 }
                    )

                    menuDivider

                    sectionLabel(L("Bas-Konuş Tuşu").uppercased())

                    HStack(spacing: 3) {
                        ForEach(PushToTalkModifier.allCases) { mod in
                            let active = controller.shortcutSettings.pushToTalkModifier == mod
                            Button {
                                controller.shortcutSettings.pushToTalkModifier = mod
                            } label: {
                                Text(mod.shortLabel)
                                    .font(.system(size: 10.5, weight: active ? .bold : .medium, design: .monospaced))
                                    .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5.5)
                                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? HercaiTheme.red : Color.clear))
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }
                    .padding(2.5)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.05)))
                    .padding(.horizontal, 6)
                }
                .padding(.horizontal, 6)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
        }
        .onDisappear {
            controller.isRecordingShortcut = false
        }
    }

    // MARK: - 12. 30-Second Minimalist First-Launch Onboarding View

    private var onboardingView: some View {
        let p = controller.permissions.status
        let quickProviders: [ProviderID] = [.cerebras, .groq, .gemini, .openRouter, .codexCLI, .claudeCLI, .ollama]

        return VStack(spacing: 0) {
            HStack {
                HStack(spacing: 7) {
                    if let mark = HercaiBrandAssets.mark {
                        Image(nsImage: mark)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 17, height: 17)
                    }
                    Text(L("Hızlı Kurulum"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HercaiTheme.textPrimary)
                }

                Spacer()

                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { idx in
                        Capsule()
                            .fill(idx == onboardingStep ? HercaiTheme.redBright : Color.white.opacity(0.18))
                            .frame(width: idx == onboardingStep ? 16 : 6, height: 5)
                            .animation(.easeInOut(duration: 0.2), value: onboardingStep)
                    }
                }

                Button(L("Atla")) {
                    controller.completeOnboarding()
                    router.pop(to: .home)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HercaiTheme.textMuted)
                .buttonStyle(.plain)
                .pointerCursor()
                .padding(.leading, 8)
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 7)

            menuDivider
                .padding(.horizontal, 6)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if onboardingStep == 0 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("Hercai’ye Hoş Geldin"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(HercaiTheme.textPrimary)
                            Text(L("Mac’ini sesinle ve tek kısayolla yöneten açık kaynak yapay zeka asistanın."))
                                .font(.system(size: 12))
                                .foregroundStyle(HercaiTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 8)

                        sectionLabel(L("DİL SEÇ"))
                        LanguageSelectMenuButton(
                            options: languageOptions,
                            selectedCode: controller.preferredLanguage
                        ) { chosenCode in
                            controller.preferredLanguage = chosenCode
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)

                        sectionLabel(L("GÖRÜNÜM SEÇ"))
                        HStack(spacing: 3) {
                            ForEach(HercaiPresentationMode.allCases, id: \.self) { mode in
                                let active = controller.presentationMode == mode
                                Button {
                                    controller.presentationMode = mode
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: presentationIcon(for: mode))
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text(mode.localizedTitle(language: controller.preferredLanguage))
                                            .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                    }
                                    .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? HercaiTheme.red : Color.clear))
                                }
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                        }
                        .padding(2.5)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)

                        menuDivider

                        sectionLabel(L("TEMEL KISAYOLLAR"))
                        onboardingShortcutRow(L("Hercai’ye Sor / Yönlendir"), shortcut: "⌃ Space")
                        onboardingShortcutRow(L("Bas-Konuş Komut Ver"), shortcut: "Option ⌥")
                        onboardingShortcutRow(L("Anında Durdur"), shortcut: "ESC")
                    } else if onboardingStep == 1 {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("macOS İzinleri"))
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(HercaiTheme.textPrimary)
                            Text(L("Tıklama, ekran okuma ve canlı ses algılama için 3 sistem iznini aç."))
                                .font(.system(size: 11.5))
                                .foregroundStyle(HercaiTheme.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 8)

                        OpenSkyMenuRow(
                            title: L("Erişilebilirlik"),
                            hint: p.accessibility ? L("Hazır") : L("İzin Ver"),
                            hintColor: p.accessibility ? HercaiTheme.success : HercaiTheme.redBright,
                            leadingDot: p.accessibility ? HercaiTheme.success : HercaiTheme.redBright,
                            showChevron: !p.accessibility
                        ) {
                            controller.permissions.requestAccessibilityPrompt()
                        }

                        OpenSkyMenuRow(
                            title: L("Ekran Kaydı"),
                            hint: p.screenRecording ? L("Hazır") : L("İzin Ver"),
                            hintColor: p.screenRecording ? HercaiTheme.success : HercaiTheme.redBright,
                            leadingDot: p.screenRecording ? HercaiTheme.success : HercaiTheme.redBright,
                            showChevron: !p.screenRecording
                        ) {
                            controller.permissions.requestScreenRecording()
                        }

                        OpenSkyMenuRow(
                            title: L("Mikrofon"),
                            hint: p.microphone ? L("Hazır") : L("İzin Ver"),
                            hintColor: p.microphone ? HercaiTheme.success : HercaiTheme.redBright,
                            leadingDot: p.microphone ? HercaiTheme.success : HercaiTheme.redBright,
                            showChevron: !p.microphone
                        ) {
                            Task { await controller.permissions.requestMicrophone() }
                        }

                        menuDivider

                        OpenSkyMenuRow(title: L("İzin Durumunu Yenile"), hint: nil, leadingSymbol: "arrow.clockwise") {
                            controller.permissions.refresh()
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("AI Sağlayıcı Seç"))
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(HercaiTheme.textPrimary)
                            Text(L("Ücretsiz hızlı API (Cerebras / Groq / Gemini) veya aboneliğinle başla."))
                                .font(.system(size: 11.5))
                                .foregroundStyle(HercaiTheme.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                        .padding(.bottom, 6)

                        ForEach(quickProviders) { pid in
                            let selected = onboardingProvider == pid
                            OpenSkyMenuRow(
                                title: pid.shortName,
                                hint: selected ? L("Seçili") : nil,
                                hintColor: selected ? HercaiTheme.success : nil,
                                leadingImage: HercaiBrandAssets.providerLogo(for: pid),
                                leadingSymbol: HercaiBrandAssets.providerLogo(for: pid) == nil ? "cpu" : nil
                            ) {
                                onboardingProvider = pid
                                controller.selectProvider(pid)
                            }
                        }

                        if onboardingProvider.requiresAPIKey {
                            HStack(spacing: 6) {
                                SecureField(apiKeyPlaceholder(for: onboardingProvider), text: Binding(
                                    get: { controller.providers.settings(for: onboardingProvider).apiKey },
                                    set: { val in controller.providers.update(onboardingProvider) { $0.apiKey = val } }
                                ))
                                .textFieldStyle(.plain)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(HercaiTheme.textPrimary)

                                Button(L("Yapıştır")) {
                                    if let pasted = NSPasteboard.general.string(forType: .string)?
                                        .trimmingCharacters(in: .whitespacesAndNewlines),
                                       !pasted.isEmpty {
                                        controller.providers.update(onboardingProvider) { $0.apiKey = pasted }
                                    }
                                }
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(HercaiTheme.redBright)
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
                            .padding(.horizontal, 10)
                            .padding(.top, 6)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
                .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)

            menuDivider
                .padding(.horizontal, 6)

            HStack(spacing: 8) {
                if onboardingStep > 0 {
                    Button(L("Geri")) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            onboardingStep -= 1
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HercaiTheme.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.06)))
                    .buttonStyle(.plain)
                    .pointerCursor()
                }

                Button {
                    if onboardingStep < 2 {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            onboardingStep += 1
                        }
                    } else {
                        controller.selectProvider(onboardingProvider)
                        controller.completeOnboarding()
                        router.pop(to: .home)
                    }
                } label: {
                    Text(onboardingStep < 2 ? L("Devam Et") : L("Hercai’yi Başlat"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7.5)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(HercaiTheme.red))
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .padding(.top, 4)
        }
    }

    private func onboardingShortcutRow(_ title: String, shortcut: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(HercaiTheme.textPrimary)
            Spacer()
            Text(shortcut)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(HercaiTheme.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 30)
    }

    // MARK: - Shared Minimal OpenSky Components

    private func subpageHeader<Trailing: View>(
        title: String,
        backTarget: TrayRoute,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Button {
                    router.pop(to: backTarget)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(HercaiTheme.textSecondary)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color.white.opacity(0.06)))
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HercaiTheme.textPrimary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()

                Spacer(minLength: 4)

                trailing()
                    .padding(.trailing, 4)
            }
            .padding(.horizontal, 6)
            .padding(.top, 7)
            .padding(.bottom, 4)

            menuDivider
                .padding(.horizontal, 4)
        }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.75)
            .foregroundStyle(HercaiTheme.textMuted)
            .padding(.horizontal, 8)
            .padding(.top, 5)
            .padding(.bottom, 3)
    }

    private func flatToggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(HercaiTheme.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 6)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(HercaiTheme.red)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 28)
        .contentShape(Rectangle())
        .onTapGesture {
            isOn.wrappedValue.toggle()
        }
        .pointerCursor()
    }

    private var menuDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.075))
            .frame(height: 0.7)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
    }

    private var headerStatusDotColor: Color {
        if case .error = controller.agentState { return HercaiTheme.redBright }
        if controller.agentState.isBusy { return HercaiTheme.warning }
        if controller.isVoiceListening { return HercaiTheme.redBright }
        if !controller.permissions.status.allGranted { return HercaiTheme.warning }
        return HercaiTheme.success
    }

    private var headerStatusText: String {
        if case .error = controller.agentState { return L("Hata oluştu") }
        if controller.agentState.isBusy { return controller.agentState.localizedTitle(language: controller.preferredLanguage) }
        if controller.isVoiceListening { return L("Dinliyor...") }
        if !controller.permissions.status.allGranted { return L("İzin gerekiyor") }
        return L("Hazır")
    }

    private func isProviderReady(_ pid: ProviderID) -> Bool {
        if pid == .codexCLI { return controller.codexLoggedIn }
        if pid == .localLlama { return controller.localServer.hasLlamaServer }
        return controller.providers.isConfigured(pid)
    }

    private func shortModelLabel(_ modelID: String) -> String? {
        guard !modelID.isEmpty else { return nil }
        let last = modelID.split(separator: "/").last.map(String.init) ?? modelID
        return last.count > 13 ? String(last.prefix(12)) + "…" : last
    }

    private func apiKeyPlaceholder(for pid: ProviderID) -> String {
        switch pid {
        case .openRouter: return "sk-or-v1-..."
        case .groq: return "gsk_..."
        case .cerebras: return "csk-..."
        case .nvidiaNIM: return "nvapi-..."
        case .gemini: return "AIza..."
        case .anthropic: return "sk-ant-..."
        case .openAI: return "sk-..."
        default: return "API Key"
        }
    }
}

/// Full-width native macOS select box with flag on the left, language name beside it,
/// and up/down chevron at the trailing corner, popping a real dark `NSMenu` with country flags.
struct LanguageSelectMenuButton: View {
    let options: [(code: String, flag: String, name: String)]
    let selectedCode: String
    let onSelect: (String) -> Void

    @State private var anchorView: NSView?
    @State private var isHovered: Bool = false

    private var current: (code: String, flag: String, name: String) {
        options.first(where: { $0.code == selectedCode }) ?? options[0]
    }

    var body: some View {
        Button {
            showNativeMenu()
        } label: {
            HStack(spacing: 8) {
                Text(current.flag)
                    .font(.system(size: 14.5))
                Text(current.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HercaiTheme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHovered ? HercaiTheme.textPrimary : HercaiTheme.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(isHovered ? 0.08 : 0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(HercaiTheme.hairBorder, lineWidth: 0.8)
            )
            .background(
                MenuAnchorCapturer { view in
                    anchorView = view
                }
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
    }

    private func showNativeMenu() {
        guard let anchor = anchorView else { return }
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)
        let target = MenuActionHandler(onSelect: onSelect)
        objc_setAssociatedObject(menu, "hercai_lang_handler", target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        for opt in options {
            let item = NSMenuItem(
                title: "\(opt.flag)  \(opt.name)",
                action: #selector(MenuActionHandler.didPick(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.representedObject = opt.code
            item.state = (opt.code == selectedCode) ? .on : .off
            menu.addItem(item)
        }
        menu.minimumWidth = anchor.bounds.width
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }
}

private final class MenuActionHandler: NSObject {
    let onSelect: (String) -> Void
    init(onSelect: @escaping (String) -> Void) { self.onSelect = onSelect }
    @objc func didPick(_ sender: NSMenuItem) {
        if let code = sender.representedObject as? String {
            onSelect(code)
        }
    }
}

private struct MenuAnchorCapturer: NSViewRepresentable {
    let onReady: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { onReady(v) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onReady(nsView) }
    }
}

private enum MenuRowTone {
    case standard
    case accent
    case destructive
}

/// Tactile AAA macOS menu row with frosted glass hover, miniature keycap pills,
/// optional icon wells, trailing brand badge, and crisp micro-interaction timing.
private struct OpenSkyMenuRow: View {
    let title: String
    var hint: String? = nil
    var keycapHint: String? = nil
    var hintColor: Color? = nil
    var trailingImage: NSImage? = nil
    var leadingDot: Color? = nil
    var leadingImage: NSImage? = nil
    var leadingSymbol: String? = nil
    var useIconWell: Bool = false
    var isHighlightedState: Bool = false
    var showChevron: Bool = false
    var isWarningFix: Bool = false
    var monospacedTitle: Bool = false
    var tone: MenuRowTone = .standard
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                leadingView

                Text(title)
                    .font(monospacedTitle
                          ? .system(size: 11, weight: .regular, design: .monospaced)
                          : .system(size: 12.5, weight: (tone == .accent || isWarningFix || isHighlightedState) ? .medium : .regular))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 6)

                if let trailingImage {
                    HStack(spacing: 4.5) {
                        Image(nsImage: trailingImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 11.5, height: 11.5)
                            .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                        if let hint, !hint.isEmpty {
                            Text(hint)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(isHovered ? Color.white.opacity(0.92) : HercaiTheme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.white.opacity(isHovered ? 0.12 : 0.06)))
                } else if let keycapHint, !keycapHint.isEmpty {
                    Text(keycapHint)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(keycapTextColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(keycapFillColor)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(keycapBorderColor, lineWidth: 0.6)
                        )
                } else if let hint, !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 11, weight: hintColor != nil ? .semibold : .regular))
                        .foregroundStyle(isHovered ? Color.white.opacity(0.92) : (hintColor ?? HercaiTheme.textMuted))
                        .lineLimit(1)
                }

                if showChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(isHovered ? Color.white.opacity(0.82) : HercaiTheme.textMuted.opacity(0.55))
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .stroke(hoverBorderColor, lineWidth: 0.65)
            )
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.11), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
    }

    @ViewBuilder
    private var leadingView: some View {
        if let img = leadingImage {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 15, height: 15)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                .frame(width: 20, height: 20, alignment: .center)
        } else if let symbol = leadingSymbol {
            if useIconWell {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(iconWellBackground)
                        .frame(width: 20, height: 20)
                    Image(systemName: symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(iconColor)
                }
                .frame(width: 20, height: 20, alignment: .center)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 20, height: 20, alignment: .center)
            }
        } else if let dot = leadingDot {
            Circle()
                .fill(isHovered && dot != .clear && tone == .accent ? Color.white : dot)
                .frame(width: 6, height: 6)
                .frame(width: 20, height: 20, alignment: .center)
        }
    }

    private var iconWellBackground: Color {
        if isHovered && tone == .accent { return Color.white.opacity(0.18) }
        if tone == .accent || isHighlightedState { return HercaiTheme.red.opacity(0.22) }
        return Color.white.opacity(isHovered ? 0.12 : 0.065)
    }

    private var iconColor: Color {
        if isWarningFix { return isHovered ? .white : HercaiTheme.warning }
        switch tone {
        case .accent:
            return isHovered ? .white : HercaiTheme.redBright
        case .destructive:
            return isHovered ? Color(red: 1.0, green: 0.45, blue: 0.45) : HercaiTheme.textMuted
        case .standard:
            return isHovered ? .white : HercaiTheme.textSecondary
        }
    }

    private var textColor: Color {
        if isWarningFix { return isHovered ? .white : HercaiTheme.warning }
        if tone == .destructive && isHovered { return Color(red: 1.0, green: 0.48, blue: 0.48) }
        if isHovered { return .white }
        return HercaiTheme.textPrimary
    }

    private var backgroundColor: Color {
        if isWarningFix { return isHovered ? HercaiTheme.warning.opacity(0.26) : HercaiTheme.warning.opacity(0.13) }
        if isHighlightedState && !isHovered { return HercaiTheme.red.opacity(0.14) }
        guard isHovered else { return Color.clear }
        switch tone {
        case .accent: return HercaiTheme.red
        case .destructive: return HercaiTheme.red.opacity(0.16)
        case .standard: return Color.white.opacity(0.095)
        }
    }

    private var hoverBorderColor: Color {
        guard isHovered else { return Color.clear }
        switch tone {
        case .accent: return Color.white.opacity(0.14)
        case .destructive: return HercaiTheme.redBright.opacity(0.28)
        case .standard: return Color.white.opacity(0.08)
        }
    }

    private var keycapTextColor: Color {
        if tone == .destructive && isHovered { return Color(red: 1.0, green: 0.56, blue: 0.56) }
        return isHovered ? Color.white.opacity(0.92) : HercaiTheme.textMuted
    }

    private var keycapFillColor: Color {
        if isHovered && tone == .accent { return Color.white.opacity(0.16) }
        return Color.white.opacity(isHovered ? 0.09 : 0.05)
    }

    private var keycapBorderColor: Color {
        if isHovered && tone == .accent { return Color.white.opacity(0.20) }
        return Color.white.opacity(isHovered ? 0.14 : 0.085)
    }
}

/// Minimal dark transcript box below the voice orb.
private struct LiveSpokenTranscriptBox: View {
    let text: String
    var placeholder: String = "Dinliyorum..."
    let isSpeechActive: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Circle()
                .fill(isSpeechActive ? HercaiTheme.redBright : HercaiTheme.red.opacity(0.6))
                .frame(width: 6.5, height: 6.5)

            Text(text.isEmpty ? placeholder : text)
                .font(.system(size: 12.5, weight: text.isEmpty ? .regular : .medium))
                .foregroundStyle(text.isEmpty ? HercaiTheme.textMuted : HercaiTheme.textPrimary)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
    }
}

/// Force-hides AppKit `NSScrollView` vertical & horizontal scrollers and eliminates the
/// legacy 15px scrollbar gutter even when macOS "Show scroll bars: Always" is enabled.
struct HideEnclosingScrollbars: NSViewRepresentable {
    func makeNSView(context: Context) -> ScrollerDisablerView {
        ScrollerDisablerView()
    }

    func updateNSView(_ nsView: ScrollerDisablerView, context: Context) {
        nsView.disableEnclosingScrollers()
    }

    final class ScrollerDisablerView: NSView {
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            disableEnclosingScrollers()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            disableEnclosingScrollers()
            DispatchQueue.main.async { [weak self] in
                self?.disableEnclosingScrollers()
            }
        }

        override func layout() {
            super.layout()
            disableEnclosingScrollers()
        }

        func disableEnclosingScrollers() {
            var current: NSView? = self
            while let view = current {
                if let sv = view as? NSScrollView {
                    sv.hasVerticalScroller = false
                    sv.hasHorizontalScroller = false
                    sv.autohidesScrollers = true
                    sv.scrollerStyle = .overlay
                    sv.verticalScroller?.isHidden = true
                    sv.horizontalScroller?.isHidden = true
                    sv.verticalScroller?.alphaValue = 0
                    sv.horizontalScroller?.alphaValue = 0
                }
                current = view.superview
            }
        }
    }
}

private struct TokenLimitControlView: View {
    let title: String
    let value: Int
    let presets: [(String, Int)]
    let minValue: Int
    let maxValue: Int
    let onChange: (Int) -> Void

    @State private var draftText: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(HercaiTheme.textSecondary)
                Spacer()
                TextField("", text: $draftText)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HercaiTheme.textPrimary)
                    .focused($isFocused)
                    .frame(width: 82)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.055)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(isFocused ? HercaiTheme.red.opacity(0.7) : HercaiTheme.hairBorder, lineWidth: 0.8))
                    .onChange(of: draftText) { _, newText in
                        let digits = newText.filter(\.isNumber)
                        if digits != newText {
                            draftText = digits
                        }
                        if let parsed = Int(digits), parsed >= minValue {
                            onChange(min(maxValue, parsed))
                        }
                    }
                    .onSubmit {
                        commitDraft()
                    }
                    .onChange(of: isFocused) { _, focused in
                        if !focused {
                            commitDraft()
                        }
                    }
            }

            HStack(spacing: 3) {
                ForEach(presets, id: \.1) { label, presetVal in
                    let active = value == presetVal
                    Button {
                        isFocused = false
                        draftText = String(presetVal)
                        onChange(presetVal)
                    } label: {
                        Text(label)
                            .font(.system(size: 10.5, weight: active ? .semibold : .regular, design: .monospaced))
                            .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? HercaiTheme.red : Color.clear))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.045)))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .onAppear {
            draftText = String(value)
        }
        .onChange(of: value) { _, newValue in
            if !isFocused {
                draftText = String(newValue)
            }
        }
    }

    private func commitDraft() {
        let digits = draftText.filter(\.isNumber)
        if let parsed = Int(digits), parsed > 0 {
            let clamped = min(maxValue, max(minValue, parsed))
            draftText = String(clamped)
            onChange(clamped)
        } else {
            draftText = String(value)
        }
    }
}

/// Interactive macOS key-combo recorder row: click pill -> press any key combo -> live saved & re-registered!
struct ShortcutRecorderRow: View {
    let title: String
    let icon: String
    @Binding var combo: KeyCombo
    let recordingPrompt: String
    let onRecordingChanged: (Bool) -> Void

    @State private var isRecording: Bool = false
    @State private var keyMonitor: Any?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isRecording ? HercaiTheme.redBright : HercaiTheme.textSecondary)
                .frame(width: 18, height: 18)

            Text(title)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(HercaiTheme.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 6)

            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(isRecording ? recordingPrompt : combo.displayString)
                    .font(.system(size: 10, weight: isRecording ? .bold : .semibold, design: .monospaced))
                    .foregroundStyle(isRecording ? .white : HercaiTheme.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? HercaiTheme.red : Color.white.opacity(0.07))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isRecording ? HercaiTheme.redBright : Color.white.opacity(0.11), lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(Color.white.opacity(isRecording ? 0.06 : 0.025)))
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        onRecordingChanged(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = UInt32(event.keyCode)
            // Ignore bare modifier keys
            if [54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(code) {
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            var carbonMask: UInt32 = 0
            if flags.contains(.command) { carbonMask |= KeyCombo.cmdMask }
            if flags.contains(.shift)   { carbonMask |= KeyCombo.shiftMask }
            if flags.contains(.option)  { carbonMask |= KeyCombo.optionMask }
            if flags.contains(.control) { carbonMask |= KeyCombo.controlMask }

            // Allow Escape or Function keys without modifiers; otherwise require at least one modifier
            let isSpecialBareKey = (code == 53) || (code >= 96 && code <= 122)
            if carbonMask == 0 && !isSpecialBareKey {
                return nil
            }

            combo = KeyCombo(keyCode: code, modifiers: carbonMask)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if isRecording {
            isRecording = false
            onRecordingChanged(false)
        }
    }
}
