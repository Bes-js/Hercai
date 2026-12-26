import SwiftUI
import AppKit
import HercaiCore
import HercaiModels
import HercaiCapture
import HercaiOverlay

enum SettingsTab: Int, CaseIterable, Identifiable {
    case general = 0
    case permissions = 1
    case voice = 2
    case shortcuts = 3
    case aiModels = 4
    case automation = 5

    var id: Int { rawValue }

    var chapterNumber: String {
        String(format: "%02d", rawValue + 1)
    }

    var title: String {
        switch self {
        case .general: return "Genel & Görünüm"
        case .permissions: return "İzinler & Gizlilik"
        case .voice: return "Ses & Konuşma"
        case .shortcuts: return "Kısayollar"
        case .aiModels: return "Yapay Zekâ"
        case .automation: return "Otomasyon"
        }
    }

    var storyTagline: String {
        switch self {
        case .general: return "Görünüm, maskot ve kontrol sınırları"
        case .permissions: return "Güven kapıları ve gizlilik kalkanı"
        case .voice: return "Duyma, uyandırma ve sesli yanıt"
        case .shortcuts: return "Tek tuşla anında tetikleme"
        case .aiModels: return "Oturum hızı, yönlendirme ve yerel modeller"
        case .automation: return "Rutinler, eklentiler ve MCP köprüleri"
        }
    }

    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .permissions: return "lock.shield.fill"
        case .voice: return "waveform"
        case .shortcuts: return "keyboard"
        case .aiModels: return "cpu"
        case .automation: return "bolt.fill"
        }
    }
}

private final class KeyableSettingsWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Manages Hercai's standalone centered storytelling Settings & Permissions window.
/// Always closes the Tray Popover first and opens dead-center on the active display.
@MainActor
final class HercaiSettingsWindowController {
    private let controller: AppController
    private var window: KeyableSettingsWindow?
    private let state = SettingsWindowState()

    private static let windowSize = NSSize(width: 748, height: 556)

    var isVisible: Bool {
        window?.isVisible == true
    }

    init(controller: AppController) {
        self.controller = controller
    }

    func show(tab: SettingsTab = .general) {
        controller.permissions.refresh()
        state.select(tab)

        let targetFrame = Self.centeredFrame(size: Self.windowSize)

        if let existing = window {
            existing.setFrame(targetFrame, display: true)
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            DispatchQueue.main.async { [weak existing] in
                existing?.setFrame(targetFrame, display: true)
            }
            return
        }

        let win = KeyableSettingsWindow(
            contentRect: targetFrame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.isMovableByWindowBackground = true
        win.level = .floating
        win.appearance = NSAppearance(named: .darkAqua)
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        win.isReleasedWhenClosed = false

        let rootView = HercaiSettingsWindowView(
            controller: controller,
            state: state,
            onClose: { [weak self] in
                self?.dismiss()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        hosting.view.frame = NSRect(origin: .zero, size: Self.windowSize)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        win.contentViewController = hosting

        win.setFrame(targetFrame, display: true)
        win.alphaValue = 0.0
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)

        // Enforce exact center after WindowServer maps the window so it can never stick to the top bar
        DispatchQueue.main.async { [weak win] in
            win?.setFrame(targetFrame, display: true)
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            win.animator().alphaValue = 1.0
        }
        self.window = win
    }

    func dismiss() {
        guard let win = window else { return }
        controller.isRecordingShortcut = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            win.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                self?.window?.orderOut(nil)
                self?.window = nil
            }
        })
    }

    private static func centeredFrame(size: NSSize) -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(
            x: round(visible.midX - size.width / 2.0),
            y: round(visible.midY - size.height / 2.0),
            width: size.width,
            height: size.height
        )
    }
}

@MainActor
@Observable
final class SettingsWindowState {
    var selectedTab: SettingsTab = .general
    var movingDown: Bool = true

    func select(_ next: SettingsTab) {
        movingDown = next.rawValue >= selectedTab.rawValue
        selectedTab = next
    }
}

/// Editorial storytelling Settings & Permissions window with live reactive animated vignettes per chapter.
struct HercaiSettingsWindowView: View {
    @Bindable var controller: AppController
    @Bindable var state: SettingsWindowState
    let onClose: () -> Void

    @State private var newBlockedAppName: String = ""
    @State private var newRoutineName: String = ""
    @State private var newRoutineTrigger: String = ""
    @State private var newRoutineSteps: String = ""
    @State private var newMCPName: String = ""
    @State private var newMCPCommand: String = ""
    @State private var newMCPArgs: String = ""
    @State private var voicePreviewPulse: Bool = false

    private let windowBg = Color(red: 0.060, green: 0.064, blue: 0.076)
    private let sidebarBg = Color(red: 0.042, green: 0.045, blue: 0.056)
    private let cardBg = Color.white.opacity(0.042)
    private let borderCol = Color.white.opacity(0.095)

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

    private var chapterTransition: AnyTransition {
        .asymmetric(
            insertion: .offset(y: state.movingDown ? 14 : -14).combined(with: .opacity),
            removal: .offset(y: state.movingDown ? -10 : 10).combined(with: .opacity)
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 204)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(sidebarBg)

            Rectangle()
                .fill(borderCol)
                .frame(width: 1)
                .frame(maxHeight: .infinity)

            VStack(spacing: 0) {
                detailHeader
                Rectangle().fill(borderCol).frame(height: 1)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        Group {
                            switch state.selectedTab {
                            case .general:
                                generalTab
                            case .permissions:
                                permissionsTab
                            case .voice:
                                voiceTab
                            case .shortcuts:
                                shortcutsTab
                            case .aiModels:
                                aiModelsTab
                            case .automation:
                                automationTab
                            }
                        }
                        .id(state.selectedTab)
                        .transition(chapterTransition)
                    }
                    .padding(18)
                    .animation(.spring(response: 0.34, dampingFraction: 0.86), value: state.selectedTab)
                    .background(HideEnclosingScrollbars())
                }
                .scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                ZStack {
                    windowBg
                    RadialGradient(
                        colors: [HercaiTheme.red.opacity(0.10), Color.clear],
                        center: .topTrailing,
                        startRadius: 12,
                        endRadius: 340
                    )
                }
            )
        }
        .frame(width: 748, height: 556)
        .background(windowBg)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.22), .white.opacity(0.08), HercaiTheme.red.opacity(0.26)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
        .preferredColorScheme(.dark)
        .tint(HercaiTheme.red)
    }

    // MARK: - Editorial Storytelling Sidebar

    private var sidebar: some View {
        let missingPerms = !controller.permissions.status.allGranted

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let wm = HercaiBrandAssets.wordmark {
                    Image(nsImage: wm)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 17)
                } else {
                    Text("hercai")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                Spacer()
                Text(L("Ayarlar"))
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HercaiTheme.textMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 14)
            .background(SettingsWindowDragArea())

            VStack(spacing: 3.5) {
                ForEach(SettingsTab.allCases) { tab in
                    let active = state.selectedTab == tab
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                            state.select(tab)
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Text(tab.chapterNumber)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(active ? HercaiTheme.redBright : HercaiTheme.textMuted.opacity(0.65))
                                .frame(width: 18, alignment: .leading)

                            Image(systemName: tab.icon)
                                .font(.system(size: 12, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                                .frame(width: 16, alignment: .center)

                            Text(L(tab.title))
                                .font(.system(size: 12.2, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? .white : HercaiTheme.textPrimary.opacity(0.82))
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            if tab == .permissions && missingPerms {
                                Circle()
                                    .fill(HercaiTheme.warning)
                                    .frame(width: 6.5, height: 6.5)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8.5)
                        .background(
                            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                                .fill(active ? Color.white.opacity(0.09) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                                .stroke(active ? HercaiTheme.redBright.opacity(0.32) : Color.clear, lineWidth: 0.8)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 8)

            VStack(spacing: 6) {
                Button {
                    onClose()
                    controller.onOpenOnboardingWizard?()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HercaiTheme.redBright)
                        Text(L("Hızlı Kurulum Rehberi"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.86))
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
                    .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(Color.white.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).stroke(borderCol, lineWidth: 0.7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()

                Button {
                    onClose()
                    controller.previewOverlayDemo()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "cursorarrow.motionlines")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HercaiTheme.textSecondary)
                        Text(L("İmleç & Rehber Testi"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HercaiTheme.textSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
                    .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(Color.white.opacity(0.03)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
            .padding(12)
        }
    }

    // MARK: - Detail Header

    private var detailHeader: some View {
        HStack(spacing: 10) {
            Text(state.selectedTab.chapterNumber)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(HercaiTheme.redBright)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(HercaiTheme.red.opacity(0.18)))

            VStack(alignment: .leading, spacing: 1) {
                Text(L(state.selectedTab.title))
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(L(state.selectedTab.storyTagline))
                    .font(.system(size: 10.5))
                    .foregroundStyle(HercaiTheme.textMuted)
            }

            Spacer()

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(HercaiTheme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help("ESC")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(SettingsWindowDragArea())
    }

    // MARK: - 01 · General & Appearance (Live Interactive Mac + Mascot + Cursor Stage!)

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 13) {
            generalStoryStage

            settingsCard(title: L("GÖRÜNÜM & DİL")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach(HercaiPresentationMode.allCases, id: \.self) { mode in
                            let active = controller.presentationMode == mode
                            Button {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                                    controller.presentationMode = mode
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: mode == .trayMenu ? "menubar.rectangle" : "macbook")
                                        .font(.system(size: 11.5, weight: .semibold))
                                    Text(mode.localizedTitle(language: controller.preferredLanguage))
                                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                                }
                                .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? HercaiTheme.red : Color.clear))
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))

                    LanguageSelectMenuButton(
                        options: languageOptions,
                        selectedCode: controller.preferredLanguage
                    ) { chosen in
                        controller.preferredLanguage = chosen
                    }

                    toggleRow(L("Ekranda Maskot Göster"), isOn: Binding(
                        get: { controller.showDesktopMascot },
                        set: { newVal in
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                                controller.showDesktopMascot = newVal
                            }
                        }
                    ))
                    toggleRow(L("Fare ile Anında Devral"), isOn: Binding(
                        get: { controller.instantMouseTakeover },
                        set: { newVal in
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                controller.instantMouseTakeover = newVal
                            }
                        }
                    ))
                }
            }

            settingsCard(title: L("YEREL İZİNLER")) {
                VStack(spacing: 4) {
                    ForEach(ExecutionPermissionMode.allCases) { mode in
                        let selected = controller.permissionMode == mode
                        Button {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                                controller.permissionMode = mode
                            }
                        } label: {
                            HStack(spacing: 11) {
                                Image(systemName: mode.symbolName)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(selected ? (mode == .turbo ? HercaiTheme.redBright : .white) : HercaiTheme.textMuted)
                                    .frame(width: 22)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L(mode.title))
                                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? .white : HercaiTheme.textPrimary)
                                    Text(L(mode.subtitle))
                                        .font(.system(size: 11))
                                        .foregroundStyle(HercaiTheme.textMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer()

                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(mode == .turbo ? HercaiTheme.redBright : HercaiTheme.success)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7.5)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Color.white.opacity(0.08) : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                    }
                }
            }
        }
    }

    /// Live interactive miniature Mac canvas that reacts immediately to Presentation Mode, Mascot toggle,
    /// Mouse Takeover toggle, and Cursor Permission Policy!
    private var generalStoryStage: some View {
        let isIsland = controller.presentationMode == .dynamicIsland
        let mascotOn = controller.showDesktopMascot
        let mode = controller.permissionMode
        let modeColor: Color = mode == .turbo ? HercaiTheme.redBright : (mode == .requestReview ? HercaiTheme.warning : HercaiTheme.success)

        return ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.045, green: 0.048, blue: 0.060), Color(red: 0.085, green: 0.055, blue: 0.066)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(borderCol, lineWidth: 0.9))

            // Top macOS menu bar & continuous morphing Dynamic Island / Tray Menu icon
            VStack(spacing: 0) {
                ZStack {
                    // Subtle top menu bar strip
                    HStack {
                        HStack(spacing: 4) {
                            Circle().fill(.white.opacity(0.22)).frame(width: 5, height: 5)
                            Circle().fill(.white.opacity(0.22)).frame(width: 5, height: 5)
                            Circle().fill(.white.opacity(0.22)).frame(width: 5, height: 5)
                        }
                        Spacer()
                        // Classic Tray H badge (fades in when trayMenu mode selected)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(HercaiTheme.redBright)
                                .frame(width: 6, height: 6)
                            Text("H")
                                .font(.system(size: 8.5, weight: .black, design: .rounded))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .opacity(isIsland ? 0.0 : 1.0)
                        .scaleEffect(isIsland ? 0.72 : 1.0)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 22)

                    // Single persistent top notch housing that smoothly expands into Dynamic Island wings!
                    HStack(spacing: 8) {
                        if isIsland {
                            Circle().fill(HercaiTheme.redBright).frame(width: 6, height: 6)
                        }
                        Capsule()
                            .fill(Color.white.opacity(0.14))
                            .frame(width: 24, height: 3)
                        if isIsland {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 7.5))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }
                    .padding(.horizontal, isIsland ? 12 : 8)
                    .frame(width: isIsland ? 118 : 66, height: 18)
                    .background(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0,
                            bottomLeadingRadius: 9,
                            bottomTrailingRadius: 9,
                            topTrailingRadius: 0
                        )
                        .fill(Color.black)
                    )
                    .overlay(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0,
                            bottomLeadingRadius: 9,
                            bottomTrailingRadius: 9,
                            topTrailingRadius: 0
                        )
                        .stroke(isIsland ? HercaiTheme.redBright.opacity(0.55) : Color.white.opacity(0.10), lineWidth: 0.7)
                    )
                }

                Spacer(minLength: 4)

                // Center-left: Live cursor policy indicator + mouse takeover pill
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "cursorarrow.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(modeColor)
                            HStack(spacing: 5) {
                                Circle().fill(modeColor).frame(width: 5, height: 5)
                                Text(L(mode.title))
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(Color(red: 0.08, green: 0.085, blue: 0.10)))
                            .overlay(Capsule().stroke(modeColor.opacity(0.55), lineWidth: 0.8))
                        }

                        HStack(spacing: 5) {
                            Image(systemName: controller.instantMouseTakeover ? "hand.point.up.left.fill" : "lock.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(controller.instantMouseTakeover ? HercaiTheme.success : HercaiTheme.textMuted)
                            Text(controller.instantMouseTakeover ? L("Fareyi oynatınca anında bırakır") : L("Fare devralma kapalı"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(controller.instantMouseTakeover ? .white.opacity(0.84) : HercaiTheme.textMuted)
                        }
                    }

                    Spacer()

                    // Bottom-right: Live reactive Hercai Mascot preview that springs in/out when toggled!
                    ZStack(alignment: .bottomTrailing) {
                        if mascotOn {
                            HStack(alignment: .bottom, spacing: 7) {
                                Text(L("Maskot Aktif"))
                                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.65)))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.7))
                                    .padding(.bottom, 10)

                                HercaiMascotView(
                                    mood: controller.isTTSSpeaking ? .talking : .idle,
                                    size: 56,
                                    showShadow: true,
                                    audioLevel: controller.overlay.state.audioLevel,
                                    speechLipSync: controller.speechLipSync
                                )
                                .frame(width: 58, height: 58)
                            }
                            .transition(.scale(scale: 0.65, anchor: .bottomTrailing).combined(with: .opacity))
                        } else {
                            HStack(spacing: 5) {
                                Image(systemName: "eye.slash")
                                    .font(.system(size: 10.5))
                                Text(L("Maskot Gizli"))
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(HercaiTheme.textMuted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.04)))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(borderCol, lineWidth: 0.7))
                            .transition(.scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity))
                        }
                    }
                    .frame(height: 58, alignment: .bottomTrailing)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
        .frame(height: 118)
        .animation(.spring(response: 0.36, dampingFraction: 0.80), value: isIsland)
        .animation(.spring(response: 0.36, dampingFraction: 0.78), value: mascotOn)
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: mode)
        .animation(.easeInOut(duration: 0.20), value: controller.instantMouseTakeover)
    }

    // MARK: - 02 · Permissions & Privacy (Live Trust Vault Stage)

    private var permissionsTab: some View {
        let p = controller.permissions.status
        let grantedCount = [p.accessibility, p.screenRecording, p.microphone].filter { $0 }.count

        return VStack(alignment: .leading, spacing: 13) {
            // Live Security & Privacy Story Stage
            HStack(spacing: 14) {
                HStack(spacing: 8) {
                    trustPill(icon: "hand.raised.fill", label: "AX", on: p.accessibility)
                    trustPill(icon: "display", label: "Ekran", on: p.screenRecording)
                    trustPill(icon: "mic.fill", label: "Mik", on: p.microphone)
                }

                Rectangle().fill(borderCol).frame(width: 0.8, height: 42)

                HStack(spacing: 9) {
                    ZStack {
                        Circle()
                            .fill(HercaiTheme.success.opacity(0.16))
                            .frame(width: 36, height: 36)
                            .overlay(Circle().stroke(HercaiTheme.success.opacity(0.65), lineWidth: 1.0))
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(HercaiTheme.success)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(grantedCount)/3 \(L("İzin")) · \(controller.privacyBlockedApps.count) \(L("Korumalı"))")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Text(L("Veriler yerel cihazında kalır"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(HercaiTheme.textMuted)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.black.opacity(0.42)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.85))
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: grantedCount)
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: controller.privacyBlockedApps.count)

            settingsCard(title: L("macOS İZİNLERİ"), trailing: {
                Button(L("Yenile")) {
                    controller.permissions.refresh()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(HercaiTheme.redBright)
                .buttonStyle(.plain)
                .pointerCursor()
            }) {
                VStack(spacing: 8) {
                    permissionRow(
                        icon: "hand.raised.fill",
                        title: L("Erişilebilirlik"),
                        subtitle: L("Butonları okur ve tıklama / klavye eylemlerini uygular"),
                        granted: p.accessibility,
                        action: { controller.permissions.requestAccessibilityPrompt() }
                    )
                    permissionRow(
                        icon: "display",
                        title: L("Ekran Kaydı"),
                        subtitle: L("Görsel doğrulama ve OCR için ekran içeriğini okur"),
                        granted: p.screenRecording,
                        action: { controller.permissions.requestScreenRecording() }
                    )
                    permissionRow(
                        icon: "mic.fill",
                        title: L("Mikrofon"),
                        subtitle: L("Sesli komutları ve bas-konuş dikteyi yakalar"),
                        granted: p.microphone,
                        action: { Task { await controller.permissions.requestMicrophone() } }
                    )

                    if !p.accessibility {
                        HStack {
                            Spacer()
                            Button(L("Erişilebilirlik İznini Sıfırla & Yeniden İste")) {
                                controller.permissions.resetAndRequestAccessibility()
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HercaiTheme.warning)
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                        .padding(.top, 2)
                    }
                }
            }

            settingsCard(title: L("GİZLİLİK KALKANI")) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(L("Bu uygulamalar ön plandayken ekran içeriği asla yapay zekâya gönderilmez."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(HercaiTheme.textSecondary)

                    HStack(spacing: 7) {
                        TextField(L("Uygulama adı (örn. 1Password, Garanti)..."), text: $newBlockedAppName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(borderCol, lineWidth: 0.8))

                        Button(L("Ekle")) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                controller.addPrivacyBlockedApp(newBlockedAppName)
                                newBlockedAppName = ""
                            }
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6.5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HercaiTheme.red))
                        .buttonStyle(.plain)
                        .pointerCursor()

                        if let front = controller.frontmostExternalAppName() {
                            Button("+ \(front)") {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                    controller.addPrivacyBlockedApp(front)
                                }
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HercaiTheme.textPrimary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }

                    if !controller.privacyBlockedApps.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6)], spacing: 6) {
                            ForEach(controller.privacyBlockedApps, id: \.self) { app in
                                HStack(spacing: 5) {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(HercaiTheme.success)
                                    Text(app)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Button {
                                        withAnimation(.easeOut(duration: 0.18)) {
                                            controller.removePrivacyBlockedApp(app)
                                        }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(HercaiTheme.textMuted)
                                    }
                                    .buttonStyle(.plain)
                                    .pointerCursor()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.055)))
                            }
                        }
                    }
                }
            }
        }
    }

    private func trustPill(icon: String, label: String, on: Bool) -> some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill((on ? HercaiTheme.success : HercaiTheme.warning).opacity(0.15))
                    .frame(width: 34, height: 34)
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke((on ? HercaiTheme.success : HercaiTheme.warning).opacity(0.55), lineWidth: 0.9))
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(on ? HercaiTheme.success : HercaiTheme.warning)
            }
            Text(label)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(on ? .white.opacity(0.86) : HercaiTheme.textMuted)
        }
    }

    // MARK: - 03 · Voice & Speech (Live Acoustic Pipeline Stage)

    private var voiceTab: some View {
        let activeEngine = controller.ttsSettings.engine
        let voices = controller.availableTTSVoices(for: activeEngine)
        let selectedVoice = controller.ttsSettings.selectedVoiceID(for: activeEngine, language: controller.preferredLanguage)
        let activeSTTLabel = asrTabOptions.first(where: { $0.id == controller.modelHub.selectedASRModelID })?.label ?? "macOS"

        return VStack(alignment: .leading, spacing: 13) {
            // Live Audio Pipeline Story Stage
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("GİRİŞ"))
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(HercaiTheme.textMuted)
                    HStack(spacing: 5) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(HercaiTheme.redBright)
                        Text(controller.requireWakeWord ? "“Hercai” → \(activeSTTLabel)" : activeSTTLabel)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
                }

                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(HercaiTheme.textMuted)

                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    HStack(spacing: 3) {
                        ForEach(0..<7, id: \.self) { i in
                            let wave = 0.25 + 0.75 * abs(sin(t * (voicePreviewPulse ? 7.0 : 2.8) + Double(i) * 0.65))
                            let h: CGFloat = controller.enableVoiceReply ? (6 + 18 * wave) : 5
                            Capsule()
                                .fill(controller.enableVoiceReply ? HercaiTheme.redBright : Color.white.opacity(0.22))
                                .frame(width: 2.8, height: h)
                        }
                    }
                    .frame(height: 26)
                }

                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(HercaiTheme.textMuted)

                VStack(alignment: .leading, spacing: 3) {
                    Text(L("ÇIKIŞ"))
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(HercaiTheme.textMuted)
                    HStack(spacing: 5) {
                        Image(systemName: controller.enableVoiceReply ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(controller.enableVoiceReply ? HercaiTheme.success : HercaiTheme.textMuted)
                        Text(controller.enableVoiceReply ? activeEngine.shortName : L("Sessiz"))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(controller.enableVoiceReply ? .white : HercaiTheme.textMuted)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
                }

                Spacer(minLength: 8)

                // Live 1:1 lip-syncing mascot responding directly to "Sesi Test Et" & voice replies
                HercaiMascotView(
                    mood: controller.isTTSSpeaking ? .talking : (controller.isVoiceListening ? .listening : .idle),
                    size: 54,
                    showShadow: true,
                    audioLevel: controller.overlay.state.audioLevel,
                    speechLipSync: controller.speechLipSync
                )
                .frame(width: 56, height: 56)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.black.opacity(0.42)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.85))
            .animation(.spring(response: 0.30, dampingFraction: 0.82), value: controller.requireWakeWord)
            .animation(.spring(response: 0.30, dampingFraction: 0.82), value: controller.enableVoiceReply)

            settingsCard(title: L("SES ALGILAMA (STT)")) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 4) {
                        ForEach(asrTabOptions, id: \.id) { opt in
                            let active = controller.modelHub.selectedASRModelID == opt.id
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                    controller.modelHub.selectedASRModelID = opt.id
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: opt.icon)
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(opt.label)
                                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                                }
                                .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6.5)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? HercaiTheme.red : Color.clear))
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))

                    if let notice = controller.activeASRRuntimeNotice() {
                        HStack(spacing: 8) {
                            Text(notice.text)
                                .font(.system(size: 11))
                                .foregroundStyle(HercaiTheme.warning)
                            Spacer()
                            Button(notice.buttonTitle) {
                                if let cmd = notice.installCommand {
                                    controller.openTerminalLogin(command: cmd)
                                } else if let model = controller.modelHub.activeASRModel {
                                    controller.modelHub.download(model)
                                }
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red))
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HercaiTheme.warning.opacity(0.10)))
                    }

                    toggleRow(L("Sadece ‘Hercai’ ile Tetikle"), isOn: $controller.requireWakeWord)
                    toggleRow(L("Bas-Konuş Komut (Option ⌥)"), isOn: $controller.enablePushToTalkDictation)
                    toggleRow(L("Option ile Yazı Dikte Et"), isOn: $controller.optionHoldDictatesText)
                    toggleRow(L("Hoparlör Yankı Engelleme"), isOn: $controller.enableSpeakerEchoCancellation)
                }
            }

            settingsCard(title: L("SESLİ YANIT (TTS)"), trailing: {
                Button(L("Sesi Dinle")) {
                    voicePreviewPulse = true
                    controller.previewTTSVoice()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        voicePreviewPulse = false
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(HercaiTheme.redBright)
                .buttonStyle(.plain)
                .pointerCursor()
            }) {
                VStack(alignment: .leading, spacing: 10) {
                    toggleRow(L("Sesli Yanıt (TTS)"), isOn: $controller.enableVoiceReply)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 6)], spacing: 6) {
                        ForEach(TTSEngineID.allCases) { eng in
                            let current = activeEngine == eng
                            Button {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    controller.ttsSettings.engine = eng
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(current ? HercaiTheme.success : Color.white.opacity(0.22))
                                        .frame(width: 6, height: 6)
                                    Text(L(eng.displayName))
                                        .font(.system(size: 11.5, weight: current ? .semibold : .medium))
                                        .foregroundStyle(current ? .white : HercaiTheme.textSecondary)
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6.5)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(current ? HercaiTheme.red.opacity(0.22) : Color.white.opacity(0.04)))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(current ? HercaiTheme.redBright.opacity(0.65) : borderCol, lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    }

                    if !voices.isEmpty {
                        HStack {
                            Text(L("SES SEÇİMİ"))
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(HercaiTheme.textMuted)
                            Spacer()
                            if activeEngine == .appleSystem {
                                Button(L("Premium İndir")) {
                                    controller.openAppleSystemVoicesSettings()
                                }
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(HercaiTheme.redBright)
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                        }

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], spacing: 6) {
                            ForEach(voices.prefix(8)) { voice in
                                let isSelected = selectedVoice == voice.id
                                Button {
                                    controller.ttsSettings.setVoiceID(voice.id, for: activeEngine)
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(voice.name)
                                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                            .foregroundStyle(isSelected ? .white : HercaiTheme.textSecondary)
                                            .lineLimit(1)
                                        Spacer(minLength: 2)
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(HercaiTheme.success)
                                        }
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(isSelected ? Color.white.opacity(0.10) : Color.white.opacity(0.035)))
                                }
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                        }
                    }

                    if activeEngine.requiresAPIKey {
                        HStack(spacing: 7) {
                            SecureField(activeEngine == .openAITTS ? L("Boş bırakılırsa OpenAI anahtarı kullanılır") : "xi-api-key...", text: Binding(
                                get: { controller.ttsSettings.apiKey(for: activeEngine) },
                                set: { controller.ttsSettings.setAPIKey($0, for: activeEngine) }
                            ))
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(borderCol, lineWidth: 0.8))

                            Button(L("Yapıştır")) {
                                if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                                   !clip.isEmpty {
                                    controller.ttsSettings.setAPIKey(clip, for: activeEngine)
                                }
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.10)))
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                    } else if activeEngine.requiresLocalToolInstall {
                        let installed = SpeechOutputManager.isLocalToolAvailable(for: activeEngine)
                        HStack {
                            Text(installed ? "\(activeEngine.shortName) \(L("Kurulu"))" : "\(activeEngine.shortName) — \(L("Terminal’de Kur"))")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(installed ? HercaiTheme.success : HercaiTheme.warning)
                            Spacer()
                            if !installed {
                                Button(L("Kur")) {
                                    controller.installLocalTTSEngine(activeEngine)
                                }
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red))
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 04 · Shortcuts (Live Keycap Stage)

    private var shortcutsTab: some View {
        let s = controller.shortcutSettings

        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                keycapShowcase(label: L("Sor"), combo: s.askHercai.displayString, accent: HercaiTheme.redBright)
                keycapShowcase(label: L("Dinle"), combo: s.toggleListening.displayString, accent: Color(red: 0.22, green: 0.74, blue: 0.97))
                keycapShowcase(label: L("Bas-Konuş"), combo: s.pushToTalkModifier.shortLabel, accent: HercaiTheme.success)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.black.opacity(0.42)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.85))
            .animation(.spring(response: 0.30, dampingFraction: 0.82), value: s)

            settingsCard(title: L("KISAYOLLAR"), trailing: {
                Button(L("Sıfırla")) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        controller.resetShortcutsToDefaults()
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(HercaiTheme.redBright)
                .buttonStyle(.plain)
                .pointerCursor()
            }) {
                VStack(spacing: 6) {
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
                }
            }

            settingsCard(title: L("BAS-KONUŞ TUŞU")) {
                HStack(spacing: 4) {
                    ForEach(PushToTalkModifier.allCases) { mod in
                        let active = controller.shortcutSettings.pushToTalkModifier == mod
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                controller.shortcutSettings.pushToTalkModifier = mod
                            }
                        } label: {
                            Text(L(mod.displayName))
                                .font(.system(size: 11.5, weight: active ? .bold : .medium, design: .rounded))
                                .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? HercaiTheme.red : Color.clear))
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                    }
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
            }
        }
    }

    private func keycapShowcase(label: String, combo: String, accent: Color) -> some View {
        VStack(spacing: 5) {
            Text(combo)
                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6.5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.opacity(0.18)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(accent.opacity(0.60), lineWidth: 0.9))
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HercaiTheme.textMuted)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 05 · AI & Local Models (Live Neural Routing Stage)

    private var aiModelsTab: some View {
        let activeProvider = controller.providers.activeProviderID

        return VStack(alignment: .leading, spacing: 13) {
            // Live Neural Pipeline Stage
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    if let logo = HercaiBrandAssets.providerLogo(for: activeProvider) {
                        Image(nsImage: logo)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 20, height: 20)
                    } else {
                        Image(systemName: "cpu")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HercaiTheme.redBright)
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(activeProvider.displayName)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                        Text(controller.useWarmSubscriptionSessions ? L("Sıcak Oturum Aktif") : L("Soğuk Oturum"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(controller.useWarmSubscriptionSessions ? HercaiTheme.success : HercaiTheme.textMuted)
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    statusChip(
                        icon: controller.enableDualModelRouter ? "arrow.triangle.branch" : "arrow.right",
                        text: controller.enableDualModelRouter ? L("Çift Model") : L("Tek Model"),
                        active: controller.enableDualModelRouter
                    )
                    statusChip(
                        icon: controller.zeroImageMode ? "bolt.fill" : "eye.fill",
                        text: controller.zeroImageMode ? L("Sıfır-Resim") : L("Görsel"),
                        active: controller.zeroImageMode
                    )
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.black.opacity(0.42)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.85))
            .animation(.spring(response: 0.30, dampingFraction: 0.82), value: controller.useWarmSubscriptionSessions)
            .animation(.spring(response: 0.30, dampingFraction: 0.82), value: controller.enableDualModelRouter)
            .animation(.spring(response: 0.30, dampingFraction: 0.82), value: controller.zeroImageMode)

            settingsCard(title: L("MOTOR & OTURUM")) {
                VStack(spacing: 8) {
                    toggleRow(L("Aboneliklerde Sıcak Oturum"), isOn: $controller.useWarmSubscriptionSessions)
                    toggleRow(L("Sıfır-Resim Modu"), isOn: $controller.zeroImageMode)
                    toggleRow(L("Akıllı Çift-Model Yönlendirici"), isOn: $controller.enableDualModelRouter)
                }
            }

            settingsCard(title: L("YEREL MODELLER")) {
                let localModels: [ModelDescriptor] = controller.modelHub.models.filter {
                    $0.runtime == .llamaCpp || $0.runtime == .mlx || $0.runtime == .whisperCpp
                }
                VStack(spacing: 7) {
                    ForEach(localModels) { model in
                        let st = controller.modelHub.states[model.id] ?? .notInstalled
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text("\(model.estimatedDiskGB, specifier: "%.1f") GB · \(model.runtime.rawValue)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(HercaiTheme.textMuted)
                            }
                            Spacer()
                            switch st {
                            case .installed:
                                Text(L("Kurulu"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(HercaiTheme.success)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(Capsule().fill(HercaiTheme.success.opacity(0.14)))
                            case .downloading(let pct, _):
                                HStack(spacing: 6) {
                                    Text("%\(Int(pct * 100))")
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(HercaiTheme.redBright)
                                    Button(L("İptal")) {
                                        controller.modelHub.cancelDownload(for: model.id)
                                    }
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.75))
                                    .buttonStyle(.plain)
                                    .pointerCursor()
                                }
                            default:
                                Button(L("İndir")) {
                                    controller.modelHub.download(model)
                                }
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red))
                                .buttonStyle(.plain)
                                .pointerCursor()
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(Color.white.opacity(0.035)))
                    }
                }
            }
        }
    }

    private func statusChip(icon: String, text: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(active ? .white : HercaiTheme.textMuted)
        .padding(.horizontal, 8.5)
        .padding(.vertical, 5)
        .background(Capsule().fill(active ? HercaiTheme.red.opacity(0.24) : Color.white.opacity(0.05)))
        .overlay(Capsule().stroke(active ? HercaiTheme.redBright.opacity(0.55) : borderCol, lineWidth: 0.75))
    }

    // MARK: - 06 · Automation (Routines, Skills, MCP)

    private var automationTab: some View {
        VStack(alignment: .leading, spacing: 13) {
            // Live Automation Chain Summary Stage
            HStack(spacing: 10) {
                automationCounter(icon: "repeat", count: controller.routines.count, title: L("Rutin"))
                automationCounter(icon: "puzzlepiece.extension.fill", count: controller.skills.skills.filter(\.isEnabled).count, title: L("Eklenti"))
                automationCounter(icon: "bolt.horizontal.fill", count: controller.mcpServers.count, title: "MCP")
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.black.opacity(0.42)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(borderCol, lineWidth: 0.85))

            settingsCard(title: L("KİŞİSEL RUTİNLER")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        TextField(L("Rutin adı"), text: $newRoutineName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .padding(.horizontal, 8).padding(.vertical, 5.5)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
                        TextField(L("Tetikleyici söz"), text: $newRoutineTrigger)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .padding(.horizontal, 8).padding(.vertical, 5.5)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
                    }
                    HStack(spacing: 6) {
                        TextField(L("Adımlar (virgülle ayır)"), text: $newRoutineSteps)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .padding(.horizontal, 8).padding(.vertical, 5.5)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
                        Button(L("Ekle")) {
                            let steps = newRoutineSteps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                            if !newRoutineName.isEmpty && !newRoutineTrigger.isEmpty && !steps.isEmpty {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                    controller.addRoutine(name: newRoutineName, triggerPhrase: newRoutineTrigger, steps: steps)
                                    newRoutineName = ""
                                    newRoutineTrigger = ""
                                    newRoutineSteps = ""
                                }
                            }
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5.5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(HercaiTheme.red))
                        .buttonStyle(.plain)
                        .pointerCursor()
                    }

                    ForEach(controller.routines) { routine in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(routine.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text("“\(routine.triggerPhrase)” · \(routine.steps.count) \(L("adım"))")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(HercaiTheme.textMuted)
                            }
                            Spacer()
                            Button {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    controller.removeRoutine(id: routine.id)
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                                    .foregroundStyle(HercaiTheme.textMuted)
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                        }
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.035)))
                    }
                }
            }

            settingsCard(title: L("EKLENTİLER (.hercai)"), trailing: {
                Button(L("İçe Aktar")) {
                    controller.skills.presentImportPanel()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(HercaiTheme.redBright)
                .buttonStyle(.plain)
                .pointerCursor()
            }) {
                VStack(spacing: 6) {
                    if controller.skills.skills.isEmpty {
                        Text(L("Yüklü yetenek paketi yok."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(HercaiTheme.textMuted)
                    } else {
                        ForEach(controller.skills.skills) { skill in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(skill.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.white)
                                    Text(skill.description)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(HercaiTheme.textMuted)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { skill.isEnabled },
                                    set: { _ in controller.skills.toggleSkill(id: skill.id) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .pointerCursor()
                            }
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.035)))
                        }
                    }
                }
            }

            settingsCard(title: "MCP") {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        TextField(L("Ad"), text: $newMCPName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .padding(.horizontal, 8).padding(.vertical, 5.5)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
                        TextField(L("Komut (npx / uvx)"), text: $newMCPCommand)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .padding(.horizontal, 8).padding(.vertical, 5.5)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
                        Button(L("Ekle")) {
                            if !newMCPName.isEmpty && !newMCPCommand.isEmpty {
                                controller.addMCPServer(name: newMCPName, command: newMCPCommand, argsText: newMCPArgs)
                                newMCPName = ""
                                newMCPCommand = ""
                                newMCPArgs = ""
                            }
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5.5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(HercaiTheme.red))
                        .buttonStyle(.plain)
                        .pointerCursor()
                    }
                    TextField(L("Argümanlar (opsiyonel)"), text: $newMCPArgs)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.04)))
                }
            }
        }
    }

    private func automationCounter(icon: String, count: Int, title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HercaiTheme.redBright)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(count)")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(HercaiTheme.textMuted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.04)))
    }

    // MARK: - Card & Row Primitives

    private func settingsCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        settingsCard(title: title, trailing: { EmptyView() }, content: content)
    }

    private func settingsCard<Trailing: View, Content: View>(
        title: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(HercaiTheme.textMuted)
                    .tracking(0.5)
                Spacer()
                trailing()
            }
            content()
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardBg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(borderCol, lineWidth: 0.8))
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(HercaiTheme.textPrimary)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(HercaiTheme.red)
                .pointerCursor()
        }
        .padding(.vertical, 2)
    }

    private func permissionRow(
        icon: String,
        title: String,
        subtitle: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(granted ? HercaiTheme.success : HercaiTheme.warning)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill((granted ? HercaiTheme.success : HercaiTheme.warning).opacity(0.14)))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(HercaiTheme.textMuted)
            }

            Spacer(minLength: 8)

            if granted {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                    Text(L("Açık"))
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(HercaiTheme.success)
            } else {
                Button(L("İzin Ver")) {
                    action()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HercaiTheme.red))
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.035)))
    }
}

/// Native macOS drag surface for borderless SwiftUI windows: grabbing any non-button area
/// in the header or sidebar top bar smoothly drags the window via `NSWindow.performDrag(with:)`.
private struct SettingsWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragSurfaceNSView {
        DragSurfaceNSView()
    }

    func updateNSView(_ nsView: DragSurfaceNSView, context: Context) {}

    final class DragSurfaceNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
