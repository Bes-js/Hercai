import Foundation
import AppKit
import Observation
import HercaiCore
import HercaiModels
import HercaiCapture
import HercaiActions
import HercaiOverlay

public struct TimelineItem: Identifiable, Sendable {
    public enum Kind: Sendable {
        case user
        case assistant
        case action(icon: String)
        case aiExchange(AIExchangeTrace)
        case error
    }

    public let id: UUID
    public let timestamp: Date
    public let kind: Kind
    public let title: String
    public let detail: String?
    public let trace: AIExchangeTrace?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: Kind,
        title: String,
        detail: String? = nil,
        trace: AIExchangeTrace? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.title = title
        self.detail = detail
        self.trace = trace
    }
}

@MainActor
@Observable
public final class AppController {
    public let modelHub = ModelHubManager()
    public let providers = ProviderManager()
    public let localServer = LocalOmniServerManager()
    public let permissions = PermissionManager()
    public let audio = AudioCaptureManager()
    public let liveSpeech = LiveStreamingSpeechEngine()
    public let overlay = OverlayWindowController()

    public var isVoiceListening: Bool { audio.isListening || liveSpeech.isListening }
    public var isVoiceSpeechActive: Bool { audio.isSpeechActive || liveSpeech.isSpeechActive }
    public var voiceInputLevel: Float { liveSpeech.isListening ? liveSpeech.inputLevel : audio.inputLevel }
    public var livePartialTranscript: String { liveSpeech.partialTranscript }

    public private(set) var agentState: AgentState = .idle {
        didSet {
            overlay.state.agentState = agentState
            let lang = preferredLanguage
            switch agentState {
            case .idle:
                overlay.state.cursorLabel = HercaiL10n.t("Bekliyor", lang: lang)
                if !speechOutput.isSpeaking {
                    overlay.dismissMascot(celebrateFirst: oldValue.isBusy)
                }
            case .listening:
                overlay.state.cursorLabel = HercaiL10n.t("Dinliyor", lang: lang)
                if !requireWakeWord || isWakeWordArmed {
                    overlay.showMascot(mood: .listening)
                } else {
                    overlay.dismissMascot(celebrateFirst: oldValue.isBusy)
                }
                overlay.syncNotchExpansionFrame()
            case .thinking:
                overlay.state.cursorLabel = HercaiL10n.t("Düşünüyor...", lang: lang)
                overlay.showMascot(mood: .thinking)
                overlay.syncNotchExpansionFrame()
            case .acting(let summary):
                overlay.state.cursorLabel = String(summary.prefix(26))
                overlay.showMascot(mood: .acting, speech: String(summary.prefix(46)))
                overlay.syncNotchExpansionFrame()
            case .awaitingApproval:
                overlay.state.cursorLabel = HercaiL10n.t("Onay Bekliyor", lang: lang)
                overlay.showMascot(mood: .thinking, speech: HercaiL10n.t("Onaylıyor musun?", lang: lang))
            case .paused:
                overlay.state.cursorLabel = HercaiL10n.t("Duraklatıldı", lang: lang)
                overlay.showMascot(mood: .sleepy)
            case .error(let msg):
                overlay.state.cursorLabel = HercaiL10n.t("Hata", lang: lang)
                overlay.showMascot(mood: .sleepy, speech: String(msg.prefix(54)), autoHideAfter: 2.6)
            }
        }
    }
    public private(set) var logs: [AgentLogEntry] = []
    public private(set) var timeline: [TimelineItem] = []
    public private(set) var history: [AgentTurn] = []
    public private(set) var lastContext: ScreenContext?
    public private(set) var pendingApprovalAction: AgentAction?
    public var commandInput: String = ""
    public var showSetupFlow: Bool = false

    public var hasMissingRequiredComponents: Bool {
        let needsLocalOmni = providers.activeProviderID == .localLlama
        let omniInstalled = modelHub.activeOmniModel.map { modelHub.states[$0.id]?.isInstalled == true } ?? false
        let asrNeedsMLX = modelHub.activeASRModel?.runtime == .mlx
        let asrRuntimeMissing = asrNeedsMLX && !localServer.hasMLXAudio
        return (needsLocalOmni && (!localServer.hasLlamaServer || !omniInstalled)) || asrRuntimeMissing
    }

    // Configurable settings
    public var localOmniEndpoint: String = UserDefaults.standard.string(forKey: "Hercai.omniEndpoint") ?? "http://127.0.0.1:8080/v1" {
        didSet { UserDefaults.standard.set(localOmniEndpoint, forKey: "Hercai.omniEndpoint") }
    }
    public var byokAPIKey: String = UserDefaults.standard.string(forKey: "Hercai.byokAPIKey") ?? "" {
        didSet { UserDefaults.standard.set(byokAPIKey, forKey: "Hercai.byokAPIKey") }
    }
    public var anthropicAPIKey: String = UserDefaults.standard.string(forKey: "Hercai.anthropicAPIKey") ?? "" {
        didSet { UserDefaults.standard.set(anthropicAPIKey, forKey: "Hercai.anthropicAPIKey") }
    }
    public var preferredLanguage: String = UserDefaults.standard.string(forKey: "Hercai.language") ?? "en-US" {
        didSet {
            UserDefaults.standard.set(preferredLanguage, forKey: "Hercai.language")
            overlay.state.languageCode = preferredLanguage
            // Immediately refresh the live AI cursor pill when the user switches app language
            switch agentState {
            case .idle: overlay.state.cursorLabel = HercaiL10n.t("Bekliyor", lang: preferredLanguage)
            case .listening: overlay.state.cursorLabel = HercaiL10n.t("Dinliyor", lang: preferredLanguage)
            case .thinking: overlay.state.cursorLabel = HercaiL10n.t("Düşünüyor...", lang: preferredLanguage)
            case .awaitingApproval: overlay.state.cursorLabel = HercaiL10n.t("Onay Bekliyor", lang: preferredLanguage)
            case .paused: overlay.state.cursorLabel = HercaiL10n.t("Duraklatıldı", lang: preferredLanguage)
            case .error: overlay.state.cursorLabel = HercaiL10n.t("Hata", lang: preferredLanguage)
            case .acting: break
            }
        }
    }
    public var preferOnDeviceSystemSpeech: Bool = UserDefaults.standard.object(forKey: "Hercai.preferOnDeviceSpeech") as? Bool ?? true {
        didSet { UserDefaults.standard.set(preferOnDeviceSystemSpeech, forKey: "Hercai.preferOnDeviceSpeech") }
    }
    public var codexReasoningEffort: String = UserDefaults.standard.string(forKey: "Hercai.codexEffort") ?? "low" {
        didSet { UserDefaults.standard.set(codexReasoningEffort, forKey: "Hercai.codexEffort") }
    }
    public var codexCustomModel: String = UserDefaults.standard.string(forKey: "Hercai.codexModel") ?? "" {
        didSet { UserDefaults.standard.set(codexCustomModel, forKey: "Hercai.codexModel") }
    }
    public private(set) var codexLoggedIn: Bool = false
    public private(set) var codexStatusText: String = "Checking..."
    public var zeroImageMode: Bool = UserDefaults.standard.object(forKey: "Hercai.zeroImageMode") as? Bool ?? true {
        didSet { UserDefaults.standard.set(zeroImageMode, forKey: "Hercai.zeroImageMode") }
    }
    public var useWarmSubscriptionSessions: Bool = UserDefaults.standard.object(forKey: "Hercai.warmSubscriptionSessions") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(useWarmSubscriptionSessions, forKey: "Hercai.warmSubscriptionSessions")
            providers.useWarmSubscriptionSessions = useWarmSubscriptionSessions
            if !useWarmSubscriptionSessions {
                Task { await SubscriptionWarmSessionManager.shared.stopAll() }
            }
        }
    }
    public var permissionMode: ExecutionPermissionMode = {
        if let raw = UserDefaults.standard.string(forKey: "Hercai.permissionMode"),
           let mode = ExecutionPermissionMode(rawValue: raw) {
            return mode
        }
        // Seamless migration from legacy boolean toggle
        let legacyAuto = UserDefaults.standard.object(forKey: "Hercai.autoApproveMedium") as? Bool ?? true
        return legacyAuto ? .auto : .requestReview
    }() {
        didSet {
            UserDefaults.standard.set(permissionMode.rawValue, forKey: "Hercai.permissionMode")
            UserDefaults.standard.set(permissionMode != .requestReview, forKey: "Hercai.autoApproveMedium")
        }
    }
    public var autoApproveMediumRisk: Bool {
        get { permissionMode != .requestReview }
        set { permissionMode = newValue ? .auto : .requestReview }
    }
    public var showAITraceInChat: Bool = UserDefaults.standard.object(forKey: "Hercai.showAITraceInChat") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showAITraceInChat, forKey: "Hercai.showAITraceInChat") }
    }
    public var enableSpeakerEchoCancellation: Bool = UserDefaults.standard.object(forKey: "Hercai.echoCancel") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enableSpeakerEchoCancellation, forKey: "Hercai.echoCancel") }
    }
    public var requireWakeWord: Bool = UserDefaults.standard.object(forKey: "Hercai.requireWakeWord") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(requireWakeWord, forKey: "Hercai.requireWakeWord")
            overlay.state.requireWakeWord = requireWakeWord
            if !requireWakeWord {
                disarmWakeWordWindow()
            } else {
                overlay.state.isWakeWordEngaged = isWakeWordArmed
            }
            overlay.syncNotchExpansionFrame()
        }
    }
    public private(set) var isWakeWordArmed: Bool = false
    private var wakeArmTimeoutTask: Task<Void, Never>?

    public var shortcutSettings: HercaiShortcutSettings = {
        if let data = UserDefaults.standard.data(forKey: "Hercai.shortcutSettings"),
           let decoded = try? JSONDecoder().decode(HercaiShortcutSettings.self, from: data) {
            return decoded
        }
        return .defaults
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(shortcutSettings) {
                UserDefaults.standard.set(data, forKey: "Hercai.shortcutSettings")
            }
            onShortcutsChanged?(shortcutSettings)
        }
    }
    public var isRecordingShortcut: Bool = false
    public var onShortcutsChanged: ((HercaiShortcutSettings) -> Void)?

    public func resetShortcutsToDefaults() {
        shortcutSettings = .defaults
    }
    public var enableVoiceReply: Bool = UserDefaults.standard.object(forKey: "Hercai.enableVoiceReply") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enableVoiceReply, forKey: "Hercai.enableVoiceReply")
            if !enableVoiceReply { speechOutput.stop() }
        }
    }
    public var ttsSettings: TTSSettings = {
        if let data = UserDefaults.standard.data(forKey: "Hercai.ttsSettings"),
           let decoded = try? JSONDecoder().decode(TTSSettings.self, from: data) {
            return decoded
        }
        return TTSSettings()
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(ttsSettings) {
                UserDefaults.standard.set(data, forKey: "Hercai.ttsSettings")
            }
        }
    }
    public var ttsLastError: String? { speechOutput.lastError }
    public var isTTSSpeaking: Bool = false
    public var speechLipSync: SpeechLipSyncState = .silent
    public var instantMouseTakeover: Bool = UserDefaults.standard.object(forKey: "Hercai.instantMouseTakeover") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(instantMouseTakeover, forKey: "Hercai.instantMouseTakeover")
            if !instantMouseTakeover { stopMouseTakeoverMonitor() }
        }
    }
    public var showDesktopMascot: Bool = UserDefaults.standard.object(forKey: "Hercai.showDesktopMascot") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showDesktopMascot, forKey: "Hercai.showDesktopMascot")
            overlay.state.isMascotEnabled = showDesktopMascot
            if !showDesktopMascot {
                overlay.dismissMascot(celebrateFirst: false)
            }
        }
    }
    public var privacyBlockedApps: [String] = (UserDefaults.standard.stringArray(forKey: "Hercai.privacyBlockedApps") ?? PrivacyBlacklistMatcher.defaultBlockedApps) {
        didSet { UserDefaults.standard.set(privacyBlockedApps, forKey: "Hercai.privacyBlockedApps") }
    }
    public var routines: [HercaiRoutine] = {
        if let data = UserDefaults.standard.data(forKey: "Hercai.routines"),
           let decoded = try? JSONDecoder().decode([HercaiRoutine].self, from: data) {
            return decoded
        }
        return HercaiRoutine.defaults
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(routines) {
                UserDefaults.standard.set(data, forKey: "Hercai.routines")
            }
        }
    }
    public var enableDualModelRouter: Bool = UserDefaults.standard.object(forKey: "Hercai.enableDualModelRouter") as? Bool ?? false {
        didSet { UserDefaults.standard.set(enableDualModelRouter, forKey: "Hercai.enableDualModelRouter") }
    }
    public var fastProviderID: ProviderID = ProviderID(rawValue: UserDefaults.standard.string(forKey: "Hercai.fastProviderID") ?? "") ?? .cerebras {
        didSet { UserDefaults.standard.set(fastProviderID.rawValue, forKey: "Hercai.fastProviderID") }
    }
    public var smartProviderID: ProviderID = ProviderID(rawValue: UserDefaults.standard.string(forKey: "Hercai.smartProviderID") ?? "") ?? .claudeCLI {
        didSet { UserDefaults.standard.set(smartProviderID.rawValue, forKey: "Hercai.smartProviderID") }
    }
    public var enablePushToTalkDictation: Bool = UserDefaults.standard.object(forKey: "Hercai.enablePushToTalkDictation") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enablePushToTalkDictation, forKey: "Hercai.enablePushToTalkDictation") }
    }
    /// When false (default), holding Option (⌥) listens for a Hercai voice command and executes it on release.
    /// When true, holding Option (⌥) acts as Wispr-Flow text dictation and pastes into the focused app.
    public var optionHoldDictatesText: Bool = UserDefaults.standard.object(forKey: "Hercai.optionHoldDictatesText") as? Bool ?? false {
        didSet { UserDefaults.standard.set(optionHoldDictatesText, forKey: "Hercai.optionHoldDictatesText") }
    }
    public var dictationAICleanup: Bool = UserDefaults.standard.object(forKey: "Hercai.dictationAICleanup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(dictationAICleanup, forKey: "Hercai.dictationAICleanup") }
    }
    public private(set) var isDictating: Bool = false
    public private(set) var availableShortcuts: [String] = []
    public private(set) var discoveredMCPTools: [MCPToolDescriptor] = []
    public var mcpServers: [MCPServerConfig] = {
        if let data = UserDefaults.standard.data(forKey: "Hercai.mcpServers"),
           let decoded = try? JSONDecoder().decode([MCPServerConfig].self, from: data) {
            return decoded
        }
        return []
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(mcpServers) {
                UserDefaults.standard.set(data, forKey: "Hercai.mcpServers")
            }
        }
    }
    public let skills = SkillManager()
    public var hasCompletedOnboarding: Bool = UserDefaults.standard.object(forKey: "Hercai.hasCompletedOnboarding") as? Bool ?? false {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: "Hercai.hasCompletedOnboarding") }
    }
    public var hasCompletedOnboardingWizard: Bool = UserDefaults.standard.object(forKey: "Hercai.hasCompletedOnboardingWizard") as? Bool ?? false {
        didSet { UserDefaults.standard.set(hasCompletedOnboardingWizard, forKey: "Hercai.hasCompletedOnboardingWizard") }
    }

    /// True on first launch before the user completes or skips the animated Setup Wizard.
    public var shouldAutoPresentOnboarding: Bool {
        !hasCompletedOnboardingWizard
    }

    public var onOpenOnboardingWizard: (() -> Void)?

    public func completeOnboarding() {
        hasCompletedOnboarding = true
        hasCompletedOnboardingWizard = true
    }

    public var presentationMode: HercaiPresentationMode = HercaiPresentationMode(
        rawValue: UserDefaults.standard.string(forKey: "Hercai.presentationMode") ?? ""
    ) ?? .trayMenu {
        didSet {
            guard presentationMode != oldValue else { return }
            UserDefaults.standard.set(presentationMode.rawValue, forKey: "Hercai.presentationMode")
            overlay.syncPresentationMode(presentationMode)
            onPresentationModeChanged?(presentationMode)
        }
    }
    public var onPresentationModeChanged: ((HercaiPresentationMode) -> Void)?

    private let screenCapture = ScreenCaptureManager()
    private let localOCR = LocalScreenOCR()
    private let axReader = AccessibilityTreeReader()
    private let browserDOM = BrowserDOMReader()
    private let macBridge = MacAutomationBridge()
    private let mcpClient = MCPBridgeClient()
    private let executor = ActionExecutor()
    private let speechOutput = SpeechOutputManager()
    private let killSwitch = KillSwitchMonitor()
    private var activeLoopTask: Task<Void, Never>?
    private var activeLoopToken = UUID()
    private var previewDemoTask: Task<Void, Never>?
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var pendingSteeringInstructions: [String] = []
    private var mouseTakeoverMonitor: Any?
    private var takeoverLastPoint: CGPoint?
    private var takeoverAccumulatedDistance: CGFloat = 0
    private var dictationAccumulatedSegments: [String] = []
    private var dictationLatestPartial: String = ""
    private var wasListeningBeforeDictation: Bool = false

    public init() {
        wireCallbacks()
        self.showSetupFlow = hasMissingRequiredComponents
        log("Sistem", "Hercai başlatıldı · \(modelHub.hardware.chipName) (\(modelHub.hardware.totalRAMGB) GB RAM)")
        if self.showSetupFlow {
            log("Kurulum", "Eksik yerel bileşenler tespit edildi — Kurulum Akışı açılıyor.")
        }
        Task { await refreshCodexLoginStatus() }
        Task { await refreshShortcutsAndMCP() }
    }

    public func refreshCodexLoginStatus() async {
        let status = await CodexCLIOmniEngine.checkLoginStatus()
        codexLoggedIn = status.loggedIn
        codexStatusText = status.summary
    }

    public func selectProvider(_ providerID: ProviderID) {
        providers.activeProviderID = providerID
        if providerID != .localLlama && localServer.status.isRunning {
            localServer.stop()
            log("RAM", "Yerel llama-server kapatılarak RAM boşaltıldı.")
        }
        let modelName = providers.settings(for: providerID).modelID
        log("Sağlayıcı", "\(providerID.displayName) (\(modelName))")
    }

    public func selectBrainModel(_ model: ModelDescriptor) {
        modelHub.select(model)
        switch model.runtime {
        case .codexCLI:
            providers.activeProviderID = .codexCLI
            if let remote = model.remoteModelID, !remote.isEmpty {
                providers.update(.codexCLI) { $0.modelID = remote }
            }
        case .claudeCLI:
            providers.activeProviderID = .claudeCLI
            if let remote = model.remoteModelID, !remote.isEmpty {
                providers.update(.claudeCLI) { $0.modelID = remote }
            }
        case .anthropicAPI:
            providers.activeProviderID = .anthropic
            if let remote = model.remoteModelID, !remote.isEmpty {
                providers.update(.anthropic) { $0.modelID = remote }
            }
        case .byok:
            if model.endpointURL?.contains("openrouter.ai") == true {
                providers.activeProviderID = .openRouter
            } else if model.endpointURL?.contains("integrate.api.nvidia.com") == true {
                providers.activeProviderID = .nvidiaNIM
            } else if model.endpointURL?.contains("generativelanguage.googleapis.com") == true {
                providers.activeProviderID = .gemini
            } else if model.endpointURL?.contains("api.openai.com") == true {
                providers.activeProviderID = .openAI
            } else if model.endpointURL?.contains("11434") == true {
                providers.activeProviderID = .ollama
            } else {
                providers.activeProviderID = .openAI
            }
        case .llamaCpp, .mlx, .whisperCpp, .appleSpeech:
            providers.activeProviderID = .localLlama
            providers.update(.localLlama) { $0.modelID = model.name }
        }
        if providers.activeProviderID != .localLlama && localServer.status.isRunning {
            localServer.stop()
            log("RAM", "Bulut/Abonelik moduna geçildi — yerel llama-server kapatıldı.")
        }
        log("Model", "Aktif beyin: \(model.name)")
    }

    private func wireCallbacks() {
        overlay.state.wordmarkImage = HercaiBrandAssets.wordmark
        overlay.state.markImage = HercaiBrandAssets.mark
        overlay.state.languageCode = preferredLanguage
        overlay.state.isMascotEnabled = showDesktopMascot
        overlay.state.requireWakeWord = requireWakeWord
        providers.useWarmSubscriptionSessions = useWarmSubscriptionSessions
        overlay.syncPresentationMode(presentationMode)
        overlay.onToggleMicrophone = { [weak self] in
            self?.toggleVoiceListening(keepNotchVisibleWhenStopped: true)
        }
        overlay.onStopPressed = { [weak self] in
            self?.emergencyStop(reason: "ESC")
        }
        overlay.onSubmitAsk = { [weak self] prompt in
            self?.runPrompt(prompt)
        }
        overlay.onApprovalDecision = { [weak self] approved in
            self?.resolveApproval(approved: approved)
        }
        executor.onCursorMove = { [weak self] point, label in
            self?.overlay.moveAICursor(to: point, label: label ?? "Hercai")
        }
        executor.onCursorTrace = { [weak self] point, label in
            self?.overlay.snapAICursor(to: point, label: label ?? "Çiziyor...")
        }
        executor.onCursorGlide = { [weak self] point, label in
            await self?.overlay.glideAICursor(to: point, label: label ?? "Hercai")
        }
        executor.onPointerAutomationActive = { [weak self] active, targetPoint in
            self?.overlay.setAutomationClickThrough(active, targetPoint: targetPoint)
        }
        executor.onCursorClick = { [weak self] point in
            self?.overlay.triggerAIClickRipple(at: point)
        }
        executor.onHighlight = { [weak self] rect, label in
            self?.overlay.showHighlight(axRect: rect, label: label)
        }
        executor.onAnnotate = { [weak self] rect, note in
            self?.overlay.showAnnotation(rect: rect, note: note, duration: 7.5)
        }
        executor.mcpServersProvider = { [weak self] in
            self?.mcpServers ?? []
        }
        executor.ocrFindElement = { [weak self] queries, windowFrame, displayFrame, preferUpperVideoRegion in
            guard let self else { return nil }
            self.permissions.refresh()
            guard self.permissions.status.screenRecording else { return nil }
            return await self.localOCR.findBestTextMatch(
                queries: queries,
                windowFrame: windowFrame,
                displayFrame: displayFrame,
                preferUpperVideoRegion: preferUpperVideoRegion
            )
        }
        speechOutput.onLipSyncUpdated = { [weak self] lipSync in
            guard let self else { return }
            self.speechLipSync = lipSync
            self.overlay.state.speechLipSync = lipSync
        }
        speechOutput.onSpeakingChanged = { [weak self] isSpeaking in
            guard let self else { return }
            self.isTTSSpeaking = isSpeaking
            if isSpeaking {
                self.setVoiceListeningPaused(true)
                self.overlay.showMascot(mood: .talking)
            } else {
                self.speechLipSync = .silent
                self.overlay.state.speechLipSync = .silent
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard let self,
                          !self.speechOutput.isSpeaking,
                          self.activeLoopTask == nil,
                          !self.agentState.isBusy else { return }
                    self.setVoiceListeningPaused(false)
                    if !self.isVoiceListening {
                        self.overlay.dismissMascot(celebrateFirst: true)
                    } else {
                        self.overlay.showMascot(mood: .listening)
                    }
                }
            }
        }
        executor.onShortcutTriggered = { [weak self] keys in
            self?.overlay.showCursorShortcut(keys)
        }
        executor.onTextTyped = { [weak self] text in
            self?.overlay.showCursorTyping(text)
        }
        audio.onLevelUpdated = { [weak self] level in
            self?.overlay.state.audioLevel = level
        }
        audio.onSpeechStarted = { [weak self] in
            guard let self, self.activeLoopTask == nil, !self.agentState.isBusy, !self.audio.isPaused else { return }
            self.overlay.state.cursorLabel = HercaiL10n.t("Dinliyor...", lang: self.preferredLanguage)
            self.overlay.state.liveTranscript = HercaiL10n.t("Dinliyorum...", lang: self.preferredLanguage)
        }
        audio.onSpeechSegmentCompleted = { [weak self] samples in
            guard let self, self.activeLoopTask == nil, !self.agentState.isBusy, !self.audio.isPaused else { return }
            self.setVoiceListeningPaused(true)
            Task { @MainActor in
                await self.handleVoiceSegment(samples)
            }
        }
        liveSpeech.onLevelUpdated = { [weak self] level in
            guard let self, !self.liveSpeech.isPaused, self.activeLoopTask == nil else {
                self?.overlay.state.audioLevel = 0
                return
            }
            self.overlay.state.audioLevel = level
        }
        liveSpeech.onSpeechStarted = { [weak self] in
            guard let self, self.activeLoopTask == nil, !self.agentState.isBusy, !self.liveSpeech.isPaused else { return }
            self.overlay.state.cursorLabel = HercaiL10n.t("Dinliyor...", lang: self.preferredLanguage)
        }
        liveSpeech.onPartialTranscript = { [weak self] partial in
            guard let self, !self.liveSpeech.isPaused else { return }
            if self.isDictating {
                self.dictationLatestPartial = partial
                let preview = (self.dictationAccumulatedSegments + [partial])
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                let prefix = self.optionHoldDictatesText ? HercaiL10n.t("Dikte: ", lang: self.preferredLanguage) : ""
                let emptyLabel = self.optionHoldDictatesText
                    ? HercaiL10n.t("Dikte: konuşun...", lang: self.preferredLanguage)
                    : HercaiL10n.t("Dinliyorum...", lang: self.preferredLanguage)
                self.overlay.state.liveTranscript = preview.isEmpty ? emptyLabel : "\(prefix)\(preview)"
                return
            }
            guard self.activeLoopTask == nil, !self.agentState.isBusy else { return }
            if self.requireWakeWord && !self.isWakeWordArmed {
                // Stage 1: Lightweight macOS System STT watches silently in background until "Hercai" is heard!
                // The instant "Hercai" is detected, expand the Dynamic Island downward with the live listening wave!
                if WakeWordMatcher.evaluate(partial) != .noWakeWord {
                    self.overlay.state.isWakeWordEngaged = true
                    self.overlay.state.liveTranscript = partial
                    self.overlay.show(spawnCursorIfNeeded: false)
                    self.overlay.showMascot(mood: .listening)
                }
            } else {
                self.overlay.state.liveTranscript = partial
            }
        }
        liveSpeech.onFinalTranscript = { [weak self] finalText in
            guard let self, !self.liveSpeech.isPaused else { return }
            let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if self.isDictating {
                self.dictationAccumulatedSegments.append(trimmed)
                self.dictationLatestPartial = ""
                let preview = self.dictationAccumulatedSegments.joined(separator: " ")
                let prefix = self.optionHoldDictatesText ? "Dikte: " : ""
                self.overlay.state.liveTranscript = "\(prefix)\(preview)"
                return
            }
            guard self.activeLoopTask == nil, !self.agentState.isBusy else { return }

            // Two-Stage Wake-Word Gate:
            // When `requireWakeWord` is enabled, lightweight macOS System STT checks for "Hercai" FIRST.
            // Selected local STT models (Qwen3 / Whisper) are ONLY invoked AFTER "Hercai" is detected!
            if self.requireWakeWord && !self.isWakeWordArmed {
                let gateMatch = WakeWordMatcher.evaluate(trimmed)
                switch gateMatch {
                case .noWakeWord:
                    _ = self.liveSpeech.drainRecordedPCM16k()
                    if self.overlay.state.isWakeWordEngaged {
                        self.overlay.state.isWakeWordEngaged = false
                        self.overlay.state.liveTranscript = ""
                        self.overlay.syncNotchExpansionFrame()
                        self.overlay.dismissMascot(celebrateFirst: false)
                    }
                    self.log("Uyandırma", "Sistem STT’de ‘Hercai’ yok — yerel model atlandı.")
                    return
                case .wakeWordOnly:
                    _ = self.liveSpeech.drainRecordedPCM16k()
                    self.armWakeWordCommandWindow()
                    return
                case .command(let systemCommand):
                    let capturedPCM = self.liveSpeech.drainRecordedPCM16k()
                    self.overlay.state.isWakeWordEngaged = true
                    self.overlay.show(spawnCursorIfNeeded: false)
                    self.setVoiceListeningPaused(true)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let resolved = await self.refineTranscriptWithSelectedASR(liveText: trimmed, pcm16k: capturedPCM)
                        let stripped = WakeWordMatcher.stripLeadingWakeWord(resolved)
                        let finalCmd = stripped.isEmpty ? systemCommand : stripped
                        guard !finalCmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            self.overlay.state.isWakeWordEngaged = false
                            self.overlay.syncNotchExpansionFrame()
                            self.setVoiceListeningPaused(false)
                            return
                        }
                        self.overlay.state.liveTranscript = finalCmd
                        self.log("Canlı STT", "\"\(finalCmd)\"")
                        self.overlay.state.isWakeWordEngaged = false
                        self.runPrompt(finalCmd)
                    }
                    return
                }
            }

            let wasArmed = self.isWakeWordArmed
            if wasArmed {
                self.disarmWakeWordWindow()
            }
            let capturedPCM = self.liveSpeech.drainRecordedPCM16k()
            self.setVoiceListeningPaused(true)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let resolved = await self.refineTranscriptWithSelectedASR(liveText: trimmed, pcm16k: capturedPCM)
                let cleaned = WakeWordMatcher.stripLeadingWakeWord(resolved)
                guard !cleaned.isEmpty else {
                    self.setVoiceListeningPaused(false)
                    return
                }
                self.overlay.state.liveTranscript = cleaned
                self.log("Canlı STT", "\"\(cleaned)\"")
                self.runPrompt(cleaned)
            }
        }
        liveSpeech.onError = { [weak self] message in
            self?.log("Canlı STT", message)
        }
        killSwitch.start { [weak self] in
            self?.emergencyStop(reason: "ESC")
        }
    }

    /// Always use hybrid live streaming capture so EVERY STT engine (`macOS`, `Qwen3`, `Whisper`)
    /// shows instant word-by-word live transcripts while speaking AND passes captured 16 kHz PCM
    /// to Qwen3/Whisper for high-accuracy final transcription when selected!
    private var shouldUseLiveStreamingSpeech: Bool {
        true
    }

    /// Returns a helpful status notice + 1-click install command if the user selected Qwen3/Whisper
    /// without its CLI runner or downloaded weights.
    public func activeASRRuntimeNotice() -> (text: String, buttonTitle: String, installCommand: String?)? {
        guard let model = modelHub.activeASRModel, model.runtime != .appleSpeech else { return nil }
        localServer.refreshRuntimeAvailability()
        if model.runtime == .mlx && !localServer.hasMLXAudio {
            let venvDir = LocalOmniServerManager.venvPythonURL.deletingLastPathComponent().deletingLastPathComponent()
            return (
                "Qwen3 için mlx-audio kurulu değil (şimdilik macOS STT kullanılıyor)",
                "Kur",
                "mkdir -p \"\(venvDir.deletingLastPathComponent().path)\" && python3 -m venv \"\(venvDir.path)\" && \"\(LocalOmniServerManager.venvPythonURL.path)\" -m pip install -q mlx-audio && echo 'mlx-audio hazır!'"
            )
        }
        if model.runtime == .whisperCpp && !LocalSubprocessASREngine.hasWhisperCLI() {
            return (
                "Whisper için whisper-cli kurulu değil (şimdilik macOS STT kullanılıyor)",
                "Brew ile Kur",
                "brew install whisper-cpp && echo 'whisper-cli hazır!'"
            )
        }
        if case .installed = modelHub.states[model.id] {
            return nil
        }
        return ("\(model.name) henüz indirilmedi (şimdilik macOS STT kullanılıyor)", "İndir", nil)
    }

    /// Refines the live streaming transcript with local Qwen3-ASR or whisper.cpp when selected & ready,
    /// seamlessly falling back to the live transcript if anything fails.
    private func refineTranscriptWithSelectedASR(liveText: String, pcm16k: [Float]) async -> String {
        guard let model = modelHub.activeASRModel,
              model.runtime != .appleSpeech,
              pcm16k.count >= 4000,
              case .installed(let dir) = modelHub.states[model.id] else {
            return liveText
        }

        localServer.refreshRuntimeAvailability()
        if model.runtime == .mlx && !localServer.hasMLXAudio {
            return liveText
        }
        if model.runtime == .whisperCpp && !LocalSubprocessASREngine.hasWhisperCLI() {
            return liveText
        }

        let shortLabel = model.id.contains("qwen") ? "Qwen3" : "Whisper"
        overlay.state.liveTranscript = "\(shortLabel) çözüyor..."
        let engine = LocalSubprocessASREngine(
            engineName: model.name,
            modelDirectory: dir,
            runtime: model.runtime
        )
        do {
            let result = try await engine.transcribe(pcm16kMono: pcm16k, languageHint: preferredLanguage)
            let refined = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !refined.isEmpty {
                log("ASR (\(shortLabel))", "(\(result.durationMs) ms) \"\(refined)\"")
                return refined
            }
        } catch {
            log("ASR (\(shortLabel))", "Yedek canlı metne geçildi: \(error.localizedDescription)")
        }
        return liveText
    }

    public func toggleVoiceListening(keepNotchVisibleWhenStopped: Bool = false) {
        killSwitch.ensureActive()
        if isVoiceListening {
            disarmWakeWordWindow()
            audio.stop()
            liveSpeech.stop()
            if agentState == .listening {
                agentState = .idle
            }
            overlay.showMicMutedBrieflyAndCollapse(duration: 2.5)
            log("Ses", "Mikrofon dinlemesi durduruldu.")
        } else {
            permissions.refresh()
            guard permissions.status.microphone else {
                Task { await permissions.requestMicrophone() }
                log("İzin", "Mikrofon izni istendi.")
                return
            }

            if shouldUseLiveStreamingSpeech {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let authorized = await LiveStreamingSpeechEngine.requestAuthorization()
                    guard authorized else {
                        self.log("İzin", "macOS Konuşma Tanıma izni verilmedi — tamponlu ses kaydına geçiliyor.")
                        self.startBufferedAudioCapture()
                        return
                    }
                    do {
                        try self.liveSpeech.start(
                            localeIdentifier: self.preferredLanguage,
                            preferOnDevice: self.preferOnDeviceSystemSpeech,
                            enableEchoCancellation: self.enableSpeakerEchoCancellation
                        )
                        self.overlay.state.requireWakeWord = self.requireWakeWord
                        self.overlay.state.isWakeWordEngaged = false
                        self.overlay.state.isVoiceListening = true
                        self.agentState = .listening
                        self.overlay.state.cursorLabel = HercaiL10n.t("Canlı Dinliyor", lang: self.preferredLanguage)
                        self.overlay.state.liveTranscript = ""
                        if self.requireWakeWord {
                            // Stay sleekly tucked in the notch in passive standby until "Hercai" is spoken!
                            self.overlay.syncNotchExpansionFrame()
                        } else {
                            self.overlay.show(spawnCursorIfNeeded: true)
                        }
                        let aecTag = self.liveSpeech.isEchoCancellationActive ? "AEC Hoparlör Engelleme AÇIK" : "Standart"
                        self.log("Ses", "Canlı akış STT aktif (\(self.preferredLanguage) · \(aecTag)).")
                    } catch {
                        self.log("Ses", "Canlı akış başlatılamadı (\(error.localizedDescription)) — yedek ses kaydına geçiliyor.")
                        self.startBufferedAudioCapture()
                    }
                }
            } else {
                startBufferedAudioCapture()
            }
        }
    }

    private func startBufferedAudioCapture() {
        do {
            try audio.start(enableEchoCancellation: enableSpeakerEchoCancellation)
            overlay.state.requireWakeWord = requireWakeWord
            overlay.state.isWakeWordEngaged = false
            overlay.state.isVoiceListening = true
            agentState = .listening
            overlay.state.cursorLabel = HercaiL10n.t("Dinliyor", lang: preferredLanguage)
            overlay.state.liveTranscript = ""
            if requireWakeWord {
                overlay.syncNotchExpansionFrame()
            } else {
                overlay.show(spawnCursorIfNeeded: true)
            }
            let aecTag = audio.isEchoCancellationActive ? " · AEC AÇIK" : ""
            log("Ses", "Canlı dinleme aktif (ASR: \(modelHub.activeASRModel?.name ?? "Varsayılan")\(aecTag)).")
        } catch {
            agentState = .error(error.localizedDescription)
            log("Hata", error.localizedDescription)
        }
    }

    /// Arms a 9-second active command window after macOS System STT hears bare "Hercai"
    /// so the user's very next utterance is transcribed directly by the selected STT model (Qwen3 / Whisper / macOS).
    private func armWakeWordCommandWindow() {
        wakeArmTimeoutTask?.cancel()
        isWakeWordArmed = true
        overlay.state.isWakeWordEngaged = true
        liveSpeech.clearRecordedPCM16k()
        NSSound(named: "Tink")?.play()
        overlay.show(spawnCursorIfNeeded: false)
        overlay.state.liveTranscript = HercaiL10n.t("Dinliyorum...", lang: preferredLanguage)
        overlay.showMascot(mood: .listening, speech: HercaiL10n.t("Dinliyorum...", lang: preferredLanguage))
        log("Uyandırma", "‘Hercai’ algılandı — seçili STT modeli (\(modelHub.activeASRModel?.name ?? "macOS")) 9 sn aktif.")

        wakeArmTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(9.0))
            guard !Task.isCancelled, let self, self.isWakeWordArmed else { return }
            self.disarmWakeWordWindow()
            if self.isVoiceListening && !self.agentState.isBusy {
                self.overlay.state.liveTranscript = ""
                self.overlay.dismissMascot(celebrateFirst: false)
            }
        }
    }

    private func disarmWakeWordWindow() {
        wakeArmTimeoutTask?.cancel()
        wakeArmTimeoutTask = nil
        isWakeWordArmed = false
        overlay.state.isWakeWordEngaged = false
        overlay.syncNotchExpansionFrame()
    }

    /// Applies optional wake-word filtering ("Hercai ...") and strips leading wake words cleanly.
    private func filterVoiceTranscript(_ raw: String) -> String? {
        switch WakeWordMatcher.evaluate(raw) {
        case .command(let cmd):
            return cmd
        case .wakeWordOnly:
            return requireWakeWord ? nil : raw
        case .noWakeWord:
            return requireWakeWord ? nil : raw
        }
    }

    public func submitCommand() {
        let prompt = commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        commandInput = ""
        runPrompt(prompt)
    }

    public func clearConversation() {
        timeline.removeAll()
        history.removeAll()
        logs.removeAll()
    }

    public func runPrompt(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        killSwitch.ensureActive()

        // Mid-Task Live Steering: if Hercai is actively running a task, steer or stop it cleanly!
        if activeLoopTask != nil && agentState.isBusy {
            let lower = trimmed.lowercased(with: Locale(identifier: "tr_TR"))
            let stopKeywords = ["dur", "durdur", "iptal", "vazgeç", "stop", "cancel"]
            if stopKeywords.contains(lower) {
                emergencyStop(reason: "Komut ile durduruldu")
                return
            }
            pendingSteeringInstructions.append(trimmed)
            overlay.state.liveTranscript = "Yönlendiriliyor: \(trimmed)"
            overlay.showCursorStatus(icon: "arrow.triangle.branch", text: "Yönlendiriliyor: \(trimmed)")
            timeline.append(TimelineItem(kind: .user, title: "Yönlendirme: \(trimmed)"))
            log("Yönlendirme", trimmed)
            history.append(AgentTurn(role: "user", content: "[LIVE STEERING] \(trimmed)"))
            return
        }

        interrupt(reason: "Yeni komut")
        speechOutput.stop()
        pendingSteeringInstructions.removeAll()
        // Immediately hardware-pause mic BEFORE spawning task so zero speech/noise leaks while busy
        setVoiceListeningPaused(true)
        overlay.state.audioLevel = 0
        overlay.show()
        overlay.state.liveTranscript = trimmed
        timeline.append(TimelineItem(kind: .user, title: trimmed))
        log("Kullanıcı", trimmed)
        history.append(AgentTurn(role: "user", content: trimmed))

        let loopToken = UUID()
        activeLoopToken = loopToken
        activeLoopTask = Task { [weak self] in
            guard let self else { return }
            await self.executeAgentLoop(userPrompt: trimmed, token: loopToken)
        }
    }

    // MARK: - Privacy Blacklist & Personal Routines Management

    public func addPrivacyBlockedApp(_ rawName: String) {
        let cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if !privacyBlockedApps.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            privacyBlockedApps.append(cleaned)
        }
    }

    public func removePrivacyBlockedApp(_ name: String) {
        privacyBlockedApps.removeAll { $0 == name }
    }

    public func frontmostExternalAppName() -> String? {
        let ctx = axReader.readFrontmostContext()
        let trimmed = ctx.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "Hercai", trimmed != "Masaüstü" else { return nil }
        return trimmed
    }

    public func addRoutine(name: String, triggerPhrase: String, steps: [String]) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTrigger = triggerPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSteps = steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanName.isEmpty, !cleanTrigger.isEmpty, !cleanSteps.isEmpty else { return }
        routines.append(HercaiRoutine(name: cleanName, triggerPhrase: cleanTrigger, steps: cleanSteps))
    }

    public func removeRoutine(id: UUID) {
        routines.removeAll { $0.id == id }
    }

    public func runRoutine(_ routine: HercaiRoutine) {
        runPrompt(routine.triggerPhrase)
    }

    private func executeRoutineSteps(_ routine: HercaiRoutine, context: ScreenContext) async {
        overlay.state.liveTranscript = "Rutin: \(routine.name)"
        timeline.append(TimelineItem(kind: .action(icon: "sparkles"), title: "Rutin başlatıldı: \(routine.name)"))
        log("Rutin", "Çalıştırılıyor: \(routine.name)")

        for step in routine.steps {
            if Task.isCancelled { return }
            let action: AgentAction? = parseRoutineStep(step)
            if let action {
                agentState = .acting(action.localizedSummary(language: preferredLanguage))
                do {
                    let outcome = try await executor.execute(action, in: context)
                    overlay.state.liveTranscript = outcome
                    timeline.append(TimelineItem(kind: .action(icon: "checkmark.circle.fill"), title: outcome))
                    log("Rutin", outcome)
                    try? await Task.sleep(for: .milliseconds(250))
                } catch {
                    log("Rutin Hatası", error.localizedDescription)
                }
            }
        }
        let reply = "\(routine.name) tamamlandı."
        overlay.state.liveTranscript = reply
        overlay.showCursorReply(reply)
        timeline.append(TimelineItem(kind: .assistant, title: reply))
        speakReplyIfEnabled(reply)
    }

    private func parseRoutineStep(_ raw: String) -> AgentAction? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("openapp:") {
            let app = String(s.dropFirst("openapp:".count)).trimmingCharacters(in: .whitespaces)
            return app.isEmpty ? nil : .openApp(name: app)
        }
        if s.lowercased().hasPrefix("url:") {
            let url = String(s.dropFirst("url:".count)).trimmingCharacters(in: .whitespaces)
            return url.isEmpty ? nil : .openURL(url: url, app: nil)
        }
        if s.lowercased().hasPrefix("system:") {
            let parts = String(s.dropFirst("system:".count)).split(separator: ":").map(String.init)
            guard let cmd = parts.first, !cmd.isEmpty else { return nil }
            let val = parts.count > 1 ? Int(parts[1]) : nil
            return .systemControl(command: cmd, value: val)
        }
        if let fast = Self.detectDirectIntent(from: s, context: lastContext ?? ScreenContext(appName: "", bundleIdentifier: nil, windowTitle: "", screenSize: CGSize(width: 1440, height: 900), isPrivacyMasked: false, elements: []))?.first {
            return fast
        }
        return .openApp(name: s)
    }

    private func speakReplyIfEnabled(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if showDesktopMascot {
            overlay.showMascot(
                mood: .talking,
                speech: String(trimmed.prefix(100)),
                autoHideAfter: enableVoiceReply ? nil : 3.4
            )
        }
        guard enableVoiceReply else { return }
        let openAIKey = providers.settings(for: .openAI).apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        speechOutput.speak(
            trimmed,
            language: preferredLanguage,
            settings: ttsSettings,
            fallbackOpenAIKey: openAIKey.isEmpty ? nil : openAIKey
        )
    }

    /// Turns technical fast-path execution outcomes into warm, playful, friendly human replies in the selected language.
    public static func friendlyFastOutcome(for action: AgentAction, rawOutcome: String, language: String) -> String {
        let code = HercaiL10n.resolvedCode(for: language)
        func pick(_ options: [String]) -> String {
            options.randomElement() ?? rawOutcome
        }

        if code == "tr" {
            switch action {
            case .domClick(let query) where query == "__skip_ad__":
                return pick([
                    "Reklamı tek hamlede uçurdum, keyfin bölünmesin!",
                    "Hop, reklam tarihe karıştı — iyi seyirler!",
                    "Reklamı şutladım, videonla baş başa kal!"
                ])
            case .seekVideo(let sec):
                let formatted = String(format: "%d:%02d", max(0, sec) / 60, max(0, sec) % 60)
                return pick([
                    "Tamamdır, \(formatted) anına ışınlandık!",
                    "Hop, videoyu tam \(formatted) noktasına aldım!"
                ])
            case .openApp(let name):
                return pick([
                    "\(name) emrine amade, ne yapıyoruz bakalım?",
                    "Hop, \(name) açıldı bile!",
                    "\(name) hazır, sahne senin!"
                ])
            case .openURL(let url, _):
                let lower = url.lowercased()
                if lower.contains("youtube.com") {
                    return pick([
                        "YouTube açıldı, mısırları hazırlayalım mı?",
                        "Hop, YouTube ekranda — ne izliyoruz bakalım?"
                    ])
                }
                return pick([
                    "Sayfayı şıp diye açtım!",
                    "Tamamdır, seni oraya ışınladım!"
                ])
            case .systemControl(let cmd, let val):
                switch cmd {
                case "volume_up":
                    return pick(["Sesi biraz açtım, ortam şenlensin!", "Tamamdır, sesi yükselttim!"])
                case "volume_down":
                    return pick(["Sesi kıstım, kulaklar biraz dinlensin!", "Hop, sesi yumuşattım!"])
                case "volume_set":
                    let v = val ?? 50
                    return "Sesi tam yüzde \(v) ayarına çektim!"
                case "mute":
                    return pick(["Şşşt, sesi tamamen kestim!", "Sessize aldım, çıt çıkmaz artık!"])
                case "unmute":
                    return pick(["Sesi geri açtım, yayındayız!", "Ses geri geldi!"])
                case "media_play_pause":
                    return pick(["Oynatmayı tık diye çevirdim!", "Tamamdır, hallettim!"])
                case "media_next":
                    return pick(["Sıradakine geçtik bile!", "Hop, sonraki parça gelsin!"])
                case "media_prev":
                    return pick(["Bir öncekine döndük!", "Geri sardım, buyur!"])
                case "dark_mode_toggle":
                    return pick(["Temayı değiştirdim, yakıştı bence!", "Işıkları ayarladım, nasıl olmuş?"])
                default:
                    return rawOutcome
                }
            default:
                return rawOutcome
            }
        }

        if code == "de" {
            switch action {
            case .domClick(let q) where q == "__skip_ad__": return "Werbung weggeklickt — viel Spaß beim Schauen!"
            case .seekVideo(let sec): return String(format: "Zack, direkt zu %d:%02d gesprungen!", max(0, sec) / 60, max(0, sec) % 60)
            case .openApp(let name): return "\(name) ist offen und bereit!"
            case .openURL(let url, _): return url.lowercased().contains("youtube.com") ? "YouTube ist offen — was schauen wir?" : "Seite ist schon offen!"
            case .systemControl(let cmd, let val):
                switch cmd {
                case "volume_up": return "Lauter gedreht!"
                case "volume_down": return "Etwas leiser gemacht!"
                case "volume_set": return "Lautstärke auf \(val ?? 50) Prozent gestellt!"
                case "mute": return "Stummgeschaltet — absolute Ruhe!"
                case "unmute": return "Ton ist wieder da!"
                case "media_play_pause": return "Wiedergabe umgeschaltet!"
                case "media_next": return "Weiter zum nächsten Track!"
                case "media_prev": return "Zurück zum vorherigen Track!"
                case "dark_mode_toggle": return "Design umgeschaltet — steht dem Mac!"
                default: return "Erledigt!"
                }
            default: return "Erledigt!"
            }
        }

        if code == "fr" {
            switch action {
            case .domClick(let q) where q == "__skip_ad__": return "Pub zapée en un éclair — bon visionnage !"
            case .seekVideo(let sec): return String(format: "Hop, on file à %d:%02d !", max(0, sec) / 60, max(0, sec) % 60)
            case .openApp(let name): return "\(name) est prêt, à toi de jouer !"
            case .openURL(let url, _): return url.lowercased().contains("youtube.com") ? "YouTube est ouvert — on regarde quoi ?" : "Page ouverte en un clin d'œil !"
            case .systemControl(let cmd, let val):
                switch cmd {
                case "volume_up": return "Volume monté !"
                case "volume_down": return "Volume baissé en douceur !"
                case "volume_set": return "Volume réglé à \(val ?? 50) pour cent !"
                case "mute": return "Chut, son coupé !"
                case "unmute": return "Le son est de retour !"
                case "media_play_pause": return "Lecture basculée !"
                case "media_next": return "Morceau suivant !"
                case "media_prev": return "Retour au morceau précédent !"
                case "dark_mode_toggle": return "Thème changé, ça rend super bien !"
                default: return "C'est fait !"
                }
            default: return "C'est fait !"
            }
        }

        if code == "es" {
            switch action {
            case .domClick(let q) where q == "__skip_ad__": return "¡Anuncio fuera de un clic, disfruta!"
            case .seekVideo(let sec): return String(format: "¡Listo, saltamos directo al %d:%02d!", max(0, sec) / 60, max(0, sec) % 60)
            case .openApp(let name): return "¡\(name) listo y a tus órdenes!"
            case .openURL(let url, _): return url.lowercased().contains("youtube.com") ? "¡YouTube abierto — qué vemos hoy?" : "¡Página abierta al instante!"
            case .systemControl(let cmd, let val):
                switch cmd {
                case "volume_up": return "¡Subí un poco el volumen!"
                case "volume_down": return "¡Bajé el volumen para que descanses!"
                case "volume_set": return "¡Volumen puesto al \(val ?? 50) por ciento!"
                case "mute": return "¡Shhh, todo en silencio!"
                case "unmute": return "¡Volvió el sonido!"
                case "media_play_pause": return "¡Reproducción cambiada!"
                case "media_next": return "¡Pasamos a la siguiente!"
                case "media_prev": return "¡Volvimos a la anterior!"
                case "dark_mode_toggle": return "¡Tema cambiado, se ve genial!"
                default: return "¡Hecho!"
                }
            default: return "¡Hecho!"
            }
        }

        // Default warm English replies (used for English and any language without custom banter bank)
        switch action {
        case .domClick(let query) where query == "__skip_ad__":
            return pick([
                "Zapped that ad in one click — enjoy!",
                "Ad is history, back to your video!",
                "Skipped it for you — zero interruptions!"
            ])
        case .seekVideo(let sec):
            let formatted = String(format: "%d:%02d", max(0, sec) / 60, max(0, sec) % 60)
            return pick([
                "Boom, jumped straight to \(formatted)!",
                "Warped right to \(formatted) for you!"
            ])
        case .openApp(let name):
            return pick([
                "\(name) is up and ready — what's next?",
                "Boom, \(name) is open!",
                "\(name) is ready, all yours!"
            ])
        case .openURL(let url, _):
            if url.lowercased().contains("youtube.com") {
                return pick([
                    "YouTube's up — grab some popcorn!",
                    "YouTube is ready, what are we watching?"
                ])
            }
            return pick([
                "Opened that page in a flash!",
                "Done, beamed you right there!"
            ])
        case .systemControl(let cmd, let val):
            switch cmd {
            case "volume_up": return pick(["Turned it up a notch!", "Volume boosted!"])
            case "volume_down": return pick(["Turned it down so your ears can chill!", "Volume softened!"])
            case "volume_set": return "Volume set right to \(val ?? 50) percent!"
            case "mute": return pick(["Shhh, muted completely!", "All quiet now!"])
            case "unmute": return pick(["Sound is back on!", "Unmuted and live!"])
            case "media_play_pause": return pick(["Toggled playback for you!", "Done!"])
            case "media_next": return pick(["Skipped to the next track!", "Next one up!"])
            case "media_prev": return pick(["Back to the previous track!", "Rewound one track!"])
            case "dark_mode_toggle": return pick(["Switched the theme — looking sharp!", "Lights adjusted!"])
            default: return "All done!"
            }
        default:
            return "All done!"
        }
    }

    public func previewTTSVoice() {
        let sample = HercaiL10n.ttsPreviewSentence(for: preferredLanguage)
        if showDesktopMascot {
            overlay.showMascot(mood: .talking, speech: String(sample.prefix(100)))
        }
        let openAIKey = providers.settings(for: .openAI).apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        speechOutput.speak(
            sample,
            language: preferredLanguage,
            settings: ttsSettings,
            fallbackOpenAIKey: openAIKey.isEmpty ? nil : openAIKey
        )
    }

    public func stopTTSSpeaking() {
        speechOutput.stop()
    }

    public func installLocalTTSEngine(_ engine: TTSEngineID) {
        guard let cmd = SpeechOutputManager.installCommand(for: engine) else { return }
        openTerminalLogin(command: cmd)
    }

    public func openAppleSystemVoicesSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public func availableTTSVoices(for engine: TTSEngineID) -> [TTSVoiceOption] {
        if engine == .appleSystem {
            return SpeechOutputManager.availableAppleVoices(for: preferredLanguage)
        }
        return TTSSettings.presetVoices(for: engine, language: preferredLanguage)
    }

    public func activeTTSSummary() -> String {
        guard enableVoiceReply else { return HercaiL10n.t("Kapalı", lang: preferredLanguage) }
        let engine = ttsSettings.engine
        let voices = availableTTSVoices(for: engine)
        let currentID = ttsSettings.selectedVoiceID(for: engine, language: preferredLanguage)
        let voiceName = voices.first(where: { $0.id == currentID })?.name ?? currentID
        return "\(engine.shortName) · \(voiceName)"
    }

    // MARK: - Instant Physical Mouse Takeover

    private func startMouseTakeoverMonitor() {
        guard instantMouseTakeover, mouseTakeoverMonitor == nil else { return }
        takeoverLastPoint = nil
        takeoverAccumulatedDistance = 0
        mouseTakeoverMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      self.instantMouseTakeover,
                      self.activeLoopTask != nil,
                      self.agentState.isBusy else { return }
                // Ignore Hercai's own synthetic mouse clicks/drags + 280ms post-click settle window
                if self.executor.isSynthesizingMouse ||
                   Date().timeIntervalSince(self.executor.lastSyntheticMouseAt) < 0.28 {
                    self.takeoverLastPoint = nil
                    self.takeoverAccumulatedDistance = 0
                    return
                }
                let loc = NSEvent.mouseLocation
                if let prev = self.takeoverLastPoint {
                    let dist = hypot(loc.x - prev.x, loc.y - prev.y)
                    // Ignore huge instantaneous warps (> 250pt in 1 tick), accumulate real hand glides
                    if dist < 250 {
                        self.takeoverAccumulatedDistance += dist
                    }
                    if self.takeoverAccumulatedDistance >= 28 {
                        self.handleInstantMouseTakeover()
                        return
                    }
                }
                self.takeoverLastPoint = loc
            }
        }
    }

    private func stopMouseTakeoverMonitor() {
        if let monitor = mouseTakeoverMonitor {
            NSEvent.removeMonitor(monitor)
            mouseTakeoverMonitor = nil
        }
        takeoverLastPoint = nil
        takeoverAccumulatedDistance = 0
    }

    private func handleInstantMouseTakeover() {
        stopMouseTakeoverMonitor()
        speechOutput.stop()
        pendingSteeringInstructions.removeAll()
        interrupt(reason: "Fare ile kontrol devralındı")
        agentState = .paused
        overlay.state.cursorLabel = HercaiL10n.t("Duraklatıldı", lang: preferredLanguage)
        overlay.state.liveTranscript = HercaiL10n.t("Kontrol sizde", lang: preferredLanguage)
        overlay.showCursorStatus(icon: "pause.fill", text: HercaiL10n.t("Kontrol sizde", lang: preferredLanguage))
        timeline.append(TimelineItem(kind: .action(icon: "hand.raised.fill"), title: "Fare hareketi algılandı — kontrol sizde"))
        log("Devralma", "Fiziksel fare hareketi ile Hercai duraklatıldı.")
    }

    public func inspectCurrentScreen() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ctx = await self.buildUnifiedScreenContext(includeScreenshotIfAllowed: false)
            self.lastContext = ctx
            self.overlay.state.isPrivacyMasked = ctx.isPrivacyMasked
            let sources = ctx.perceptionSources.joined(separator: " + ")
            let urlSuffix = ctx.browserURL.map { " · \($0)" } ?? ""
            let summary = "\(ctx.appName)\(urlSuffix) — \(ctx.elements.count) öğe [\(sources)]"
            self.timeline.append(TimelineItem(kind: .action(icon: "eye.fill"), title: summary))
            self.log("Ekran", summary)
        }
    }

    /// Unified 3-layer zero-image perception:
    /// 1) macOS Accessibility tree (`AXUIElement`)
    /// 2) Browser active URL + semantic DOM (`Safari / Chrome / Arc / Brave`)
    /// 3) Local M2 Neural Engine OCR (`Apple Vision`) when AX + DOM has < 10 elements
    private func buildUnifiedScreenContext(
        includeScreenshotIfAllowed: Bool,
        forceScreenshot: Bool = false,
        visualOverlayMode: VisualGroundingOverlayMode = .setOfMark
    ) async -> ScreenContext {
        let base = axReader.readFrontmostContext()
        // Enforce user-configured Privacy App Blacklist (never capture/OCR/DOM/screenshot blocked apps!)
        if base.isPrivacyMasked || PrivacyBlacklistMatcher.isBlocked(
            appName: base.appName,
            bundleID: base.bundleIdentifier,
            blockedApps: privacyBlockedApps
        ) {
            return ScreenContext(
                appName: base.appName,
                bundleIdentifier: base.bundleIdentifier,
                windowTitle: "[Gizlilik Kalkanı]",
                browserURL: nil,
                screenSize: base.screenSize,
                windowFrame: base.windowFrame,
                displayFrame: base.displayFrame,
                isPrivacyMasked: true,
                elements: [],
                perceptionSources: ["PrivacyShield"],
                jpegData: nil
            )
        }

        var mergedElements = base.elements
        var sources: [String] = base.elements.isEmpty ? [] : ["AX"]
        var resolvedTitle = base.windowTitle
        var resolvedURL: String? = nil
        var resolvedScrollHint: String? = nil

        // Layer 2: Browser active URL + DOM elements + viewport scroll telemetry (mapped via exact AXWebArea!)
        if let snapshot = await browserDOM.readActiveTab(
            bundleIdentifier: base.bundleIdentifier,
            startingID: (mergedElements.last?.id ?? 0) + 1,
            webAreaFrame: base.webAreaFrame
        ) {
            resolvedURL = snapshot.url
            resolvedScrollHint = snapshot.scrollHint
            if !snapshot.title.isEmpty {
                resolvedTitle = snapshot.title
            }
            if !snapshot.domElements.isEmpty {
                mergedElements.append(contentsOf: snapshot.domElements)
                sources.append("DOM")
            } else {
                sources.append("URL")
            }
        }
        let isBrowserApp = (resolvedURL != nil)
            || ["Safari", "Google Chrome", "Arc", "Brave Browser", "Microsoft Edge", "Firefox"].contains(base.appName)
        if resolvedScrollHint == nil {
            let isScrollable = isBrowserApp
                || mergedElements.contains(where: { $0.role.lowercased().contains("scroll") })
                || ["System Settings", "Sistem Ayarları", "Finder"].contains(base.appName)
            if isScrollable {
                resolvedScrollHint = "scrollable page/list — content often continues below top ads, Shorts shelves, or headers; use scroll(deltaX:0, deltaY:-6) if target is not visible yet (or deltaY:4 if cut off at top)."
            }
        }

        // Layer 3: Local Apple Vision OCR on M2 Neural Engine
        // Runs when AX+DOM is sparse (<10) OR when a browser tab lacks JS DOM so visible YouTube/web video titles
        // get real clickable `[id]` badges with exact screen coordinates!
        let needsBrowserContentOCR = isBrowserApp && !sources.contains("DOM")
        if (mergedElements.count < 10 || needsBrowserContentOCR) && permissions.status.screenRecording {
            if let ocrNodes = try? await localOCR.extractScreenTextElements(
                screenSize: base.screenSize,
                targetDisplayFrame: base.displayFrame,
                windowFrame: base.windowFrame,
                startingID: (mergedElements.last?.id ?? 0) + 1,
                maxElements: needsBrowserContentOCR ? 48 : 30
            ), !ocrNodes.isEmpty {
                var nextID = (mergedElements.last?.id ?? 0) + 1
                var addedCount = 0
                for node in ocrNodes {
                    // Deduplicate against existing AX labels in the same vicinity
                    let duplicate = mergedElements.contains { existing in
                        existing.label.caseInsensitiveCompare(node.label) == .orderedSame
                            && hypot(existing.center.x - node.center.x, existing.center.y - node.center.y) < 36
                    }
                    guard !duplicate else { continue }
                    mergedElements.append(UIElementNode(
                        id: nextID,
                        role: node.role,
                        label: node.label,
                        value: node.value,
                        x: node.x,
                        y: node.y,
                        width: node.width,
                        height: node.height,
                        isSecure: false
                    ))
                    nextID += 1
                    addedCount += 1
                }
                if addedCount > 0 {
                    sources.append("LocalOCR")
                }
            }
        }

        // Layer 4: Visually Grounded JPEG screenshot (Set-of-Mark numbered IDs for UI clicks OR 0..1000 Grid for drawing!)
        var jpegData: Data? = nil
        var capturedDisplayFrame: CGRect? = nil
        let shouldCaptureImage = forceScreenshot || (includeScreenshotIfAllowed && !zeroImageMode)
        if shouldCaptureImage && permissions.status.screenRecording {
            if let frame = try? await screenCapture.captureMainDisplay(
                force: true,
                targetDisplayFrame: base.displayFrame,
                overlayMode: visualOverlayMode,
                elements: mergedElements,
                windowFrame: base.windowFrame
            ) {
                jpegData = frame.jpegData
                capturedDisplayFrame = frame.displayFrame
                switch visualOverlayMode {
                case .coordinateGrid:
                    sources.append("Image(Grid1000)")
                case .setOfMark:
                    sources.append(forceScreenshot ? "Image(SetOfMark)" : "Image(SoM)")
                case .none:
                    sources.append(forceScreenshot ? "Image(OnDemand)" : "Image")
                }
            }
        }

        let effectiveDisplayFrame = capturedDisplayFrame ?? base.displayFrame
        return ScreenContext(
            appName: base.appName,
            bundleIdentifier: base.bundleIdentifier,
            windowTitle: resolvedTitle,
            browserURL: resolvedURL,
            screenSize: effectiveDisplayFrame?.size ?? base.screenSize,
            windowFrame: base.windowFrame,
            webAreaFrame: base.webAreaFrame,
            displayFrame: effectiveDisplayFrame,
            isPrivacyMasked: false,
            elements: mergedElements,
            perceptionSources: sources.isEmpty ? ["AX"] : sources,
            scrollHint: resolvedScrollHint,
            jpegData: jpegData
        )
    }

    /// Hard kill-switch triggered by ESC: immediately stops agent tasks, active CLI subprocesses,
    /// microphone listening, AI cursor demo, and hides the overlay HUD.
    public func emergencyStop(reason: String) {
        let wasActive = activeLoopTask != nil ||
            previewDemoTask != nil ||
            pendingApprovalAction != nil ||
            isVoiceListening ||
            overlay.state.isVisible ||
            agentState != .idle

        activeLoopTask?.cancel()
        activeLoopTask = nil
        previewDemoTask?.cancel()
        previewDemoTask = nil
        stopMouseTakeoverMonitor()
        speechOutput.stop()
        pendingSteeringInstructions.removeAll()

        if let cont = approvalContinuation {
            approvalContinuation = nil
            pendingApprovalAction = nil
            overlay.dismissCursorApproval()
            cont.resume(returning: false)
        }

        if audio.isListening {
            audio.stop()
        }
        if liveSpeech.isListening {
            liveSpeech.stop()
        }
        overlay.state.isVoiceListening = false
        overlay.state.audioLevel = 0

        overlay.state.liveTranscript = ""
        overlay.hide()
        agentState = .idle

        if wasActive {
            timeline.append(TimelineItem(kind: .action(icon: "stop.circle.fill"), title: "Durduruldu (\(reason))"))
            log("Durduruldu", "Tüm işlemler durduruldu (\(reason)).")
        }
    }

    public func interrupt(reason: String) {
        let hadWork = activeLoopTask != nil || pendingApprovalAction != nil || previewDemoTask != nil
        activeLoopTask?.cancel()
        activeLoopTask = nil
        previewDemoTask?.cancel()
        previewDemoTask = nil
        stopMouseTakeoverMonitor()
        speechOutput.stop()
        pendingSteeringInstructions.removeAll()
        if let cont = approvalContinuation {
            approvalContinuation = nil
            pendingApprovalAction = nil
            overlay.dismissCursorApproval()
            cont.resume(returning: false)
        }
        if hadWork {
            agentState = isVoiceListening ? .listening : .idle
            log("Kesme", "Ajan durduruldu (\(reason)).")
        }
    }

    public func resolveApproval(approved: Bool) {
        pendingApprovalAction = nil
        overlay.dismissCursorApproval()
        if let cont = approvalContinuation {
            approvalContinuation = nil
            cont.resume(returning: approved)
        }
    }

    public func previewOverlayDemo() {
        killSwitch.ensureActive()
        previewDemoTask?.cancel()
        overlay.show()
        log("Overlay", "Duruma duyarlı imleç demosu başlatıldı (Düşünme → Tıklama → Başarı → Hata → Bekleme).")
        previewDemoTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let screens = NSScreen.screens
            let primary = screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let p1 = CGPoint(x: primary.width * 0.34, y: primary.height * 0.34)
            let p2 = CGPoint(x: primary.width * 0.60, y: primary.height * 0.42)
            let p3 = CGPoint(x: primary.width * 0.48, y: primary.height * 0.30)

            // 1. Thinking (Purple rotating orbit + sparkles badge)
            self.agentState = .thinking
            await self.overlay.glideAICursor(to: p1, label: "Düşünüyor...")
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(950))
            if Task.isCancelled { return }

            // 2. Acting + Click shockwave (Hercai Red + recoil + dual ring ripple)
            self.agentState = .acting(HercaiL10n.t("Tıklıyor", lang: self.preferredLanguage))
            await self.overlay.glideAICursor(to: p2, label: "Tıklıyor")
            if Task.isCancelled { return }
            self.overlay.triggerAIClickRipple(at: p2)
            try? await Task.sleep(for: .milliseconds(380))
            if Task.isCancelled { return }

            // 3. Success flash (Emerald green + checkmark badge)
            self.overlay.flashCursorSuccess(duration: 1.1)
            self.overlay.showCursorReply("İşlem başarıyla tamamlandı!")
            try? await Task.sleep(for: .milliseconds(1150))
            if Task.isCancelled { return }

            // 4. Error shake (Crimson + exclamation badge + horizontal shake)
            self.overlay.flashCursorError(duration: 1.1)
            self.overlay.showCursorStatus(icon: "exclamationmark.triangle.fill", text: HercaiL10n.t("Örnek hata animasyonu", lang: self.preferredLanguage))
            try? await Task.sleep(for: .milliseconds(1150))
            if Task.isCancelled { return }

            // 5. Waiting / Paused (Warm Amber + bottom-right pause icon)
            self.agentState = .paused
            await self.overlay.glideAICursor(to: p3, label: "Bekliyor")
            if Task.isCancelled { return }
            self.overlay.showCursorStatus(icon: "pause.fill", text: HercaiL10n.t("Komut bekleniyor", lang: self.preferredLanguage))
            try? await Task.sleep(for: .milliseconds(1400))
            if Task.isCancelled { return }

            self.agentState = self.isVoiceListening ? .listening : .idle
            if !self.isVoiceListening {
                try? await Task.sleep(for: .milliseconds(1650))
                if !Task.isCancelled && !self.isVoiceListening && !self.agentState.isBusy {
                    self.overlay.hide()
                }
            }
            self.previewDemoTask = nil
        }
    }

    private func handleVoiceSegment(_ samples: [Float]) async {
        let engine = makeASREngine()
        log("ASR", "\(engine.engineName) ile ses çözülüyor...")
        do {
            let result = try await engine.transcribe(pcm16kMono: samples, languageHint: preferredLanguage)
            let transcript = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty, let cleaned = filterVoiceTranscript(transcript) else {
                setVoiceListeningPaused(false)
                return
            }
            overlay.state.liveTranscript = cleaned
            log("ASR", "(\(result.durationMs) ms) \"\(cleaned)\"")
            runPrompt(cleaned)
        } catch {
            setVoiceListeningPaused(false)
            let msg = "Ses tanıma hatası: \(error.localizedDescription)"
            timeline.append(TimelineItem(kind: .error, title: msg, detail: engine.engineName))
            log("ASR Hatası", error.localizedDescription)
        }
    }

    private func makeASREngine() -> any ASREngineProtocol {
        localServer.refreshRuntimeAvailability()
        if let model = modelHub.activeASRModel {
            if model.runtime == .appleSpeech {
                return AppleSpeechFallbackASREngine(
                    localeIdentifier: preferredLanguage,
                    preferOnDevice: preferOnDeviceSystemSpeech
                )
            }
            if case .installed(let dir) = modelHub.states[model.id] {
                if model.runtime == .mlx && !localServer.hasMLXAudio {
                    log("ASR", "mlx-audio kurulu değil — geçici olarak macOS Sistem Speech-to-Text kullanılıyor.")
                    return AppleSpeechFallbackASREngine(
                        localeIdentifier: preferredLanguage,
                        preferOnDevice: preferOnDeviceSystemSpeech
                    )
                }
                return LocalSubprocessASREngine(
                    engineName: model.name,
                    modelDirectory: dir,
                    runtime: model.runtime
                )
            }
        }
        return AppleSpeechFallbackASREngine(
            localeIdentifier: preferredLanguage,
            preferOnDevice: preferOnDeviceSystemSpeech
        )
    }

    private func makeOmniEngine() -> any OmniEngineProtocol {
        providers.makeEngine()
    }

    /// Dual-Model Router: selects Fast (e.g. Cerebras/Groq) vs Smart (e.g. Claude/Gemini/Codex) engine per step.
    private func resolveRoutedEngine(
        prompt: String,
        step: Int,
        hasScreenshot: Bool,
        previousStepFailed: Bool,
        reasoningEffortOverride: String? = nil
    ) -> (engine: any OmniEngineProtocol, tier: ModelRoutingTier, providerID: ProviderID) {
        guard enableDualModelRouter else {
            return (providers.makeEngine(reasoningEffortOverride: reasoningEffortOverride), .smart, providers.activeProviderID)
        }
        let tier = DualModelRouter.classify(
            prompt: prompt,
            step: step,
            hasScreenshot: hasScreenshot,
            previousStepFailed: previousStepFailed
        )
        let preferred = (tier == .fast) ? fastProviderID : smartProviderID
        let chosen: ProviderID = providers.isConfigured(preferred) ? preferred : providers.activeProviderID
        return (providers.makeEngine(for: chosen, reasoningEffortOverride: reasoningEffortOverride), tier, chosen)
    }

    // MARK: - macOS Shortcuts & Local MCP Bridge Management

    public func refreshShortcutsAndMCP() async {
        let shortcuts = await macBridge.listShortcuts()
        self.availableShortcuts = shortcuts

        var allTools: [MCPToolDescriptor] = []
        for server in mcpServers where server.isEnabled {
            let tools = await mcpClient.listTools(server: server)
            allTools.append(contentsOf: tools)
        }
        self.discoveredMCPTools = allTools
    }

    public func addMCPServer(name: String, command: String, argsText: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanCmd.isEmpty else { return }
        let args = argsText
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        mcpServers.append(MCPServerConfig(name: cleanName, command: cleanCmd, args: args, isEnabled: true))
        Task { await refreshShortcutsAndMCP() }
    }

    public func toggleMCPServer(id: UUID) {
        guard let idx = mcpServers.firstIndex(where: { $0.id == id }) else { return }
        mcpServers[idx].isEnabled.toggle()
        Task { await refreshShortcutsAndMCP() }
    }

    public func removeMCPServer(id: UUID) {
        mcpServers.removeAll { $0.id == id }
        discoveredMCPTools.removeAll { tool in
            !mcpServers.contains(where: { $0.name == tool.serverName && $0.isEnabled })
        }
    }

    public func runShortcutNow(_ name: String) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.overlay.show(spawnCursorIfNeeded: false)
            self.overlay.state.liveTranscript = "Kestirme: \(name)"
            do {
                let outcome = try await self.macBridge.runShortcut(name: name, input: nil)
                self.overlay.state.liveTranscript = outcome
                self.timeline.append(TimelineItem(kind: .action(icon: "bolt.circle.fill"), title: outcome))
                self.speakReplyIfEnabled(outcome)
            } catch {
                self.log("Kestirme Hatası", error.localizedDescription)
            }
        }
    }

    // MARK: - Push-to-Talk Voice Command / Dictation (Hold Left or Right Option ⌥)

    public func beginPushToTalkDictation() {
        guard enablePushToTalkDictation, !isDictating, !agentState.isBusy else { return }
        speechOutput.stop()
        isDictating = true
        dictationAccumulatedSegments.removeAll()
        dictationLatestPartial = ""
        wasListeningBeforeDictation = liveSpeech.isListening
        liveSpeech.clearRecordedPCM16k()

        // Instant 0ms visual feedback in Dynamic Island the moment Option is held
        overlay.state.isWakeWordEngaged = true
        overlay.state.isVoiceListening = true
        overlay.state.agentState = .listening
        overlay.state.liveTranscript = optionHoldDictatesText
            ? HercaiL10n.t("Dikte: konuşun...", lang: preferredLanguage)
            : HercaiL10n.t("Dinliyorum...", lang: preferredLanguage)
        overlay.show(spawnCursorIfNeeded: false)

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.permissions.refresh()
            if !self.permissions.status.microphone {
                _ = await self.permissions.requestMicrophone()
            }
            guard self.isDictating else { return }
            guard self.permissions.status.microphone else {
                self.isDictating = false
                self.overlay.state.isVoiceListening = false
                self.overlay.state.liveTranscript = HercaiL10n.t("Mikrofon izni gerekiyor", lang: self.preferredLanguage)
                return
            }
            _ = await LiveStreamingSpeechEngine.requestAuthorization()
            guard self.isDictating else { return }

            if self.liveSpeech.isListening {
                self.liveSpeech.setPaused(false)
            } else {
                do {
                    try self.liveSpeech.start(
                        localeIdentifier: self.preferredLanguage,
                        preferOnDevice: self.preferOnDeviceSystemSpeech,
                        enableEchoCancellation: self.enableSpeakerEchoCancellation
                    )
                } catch {
                    self.isDictating = false
                    self.overlay.state.isVoiceListening = false
                    self.log("Bas-Konuş Hatası", error.localizedDescription)
                }
            }
        }
    }

    public func endPushToTalkDictation() {
        guard isDictating else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Give Apple Speech 180ms to flush the trailing syllable cleanly
            try? await Task.sleep(for: .milliseconds(180))
            let capturedPCM = self.liveSpeech.drainRecordedPCM16k()
            let combinedLive = (self.dictationAccumulatedSegments + [self.dictationLatestPartial])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")

            self.isDictating = false
            self.overlay.state.isWakeWordEngaged = self.isWakeWordArmed
            self.dictationAccumulatedSegments.removeAll()
            self.dictationLatestPartial = ""
            self.overlay.syncNotchExpansionFrame()

            if !self.wasListeningBeforeDictation {
                self.liveSpeech.stop()
                self.overlay.state.isVoiceListening = false
                self.overlay.state.audioLevel = 0
            }

            // Refine via Qwen3 / Whisper if selected, falling back seamlessly to live transcript
            let finalSpoken = await self.refineTranscriptWithSelectedASR(
                liveText: combinedLive,
                pcm16k: capturedPCM
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            guard !finalSpoken.isEmpty else {
                self.overlay.state.liveTranscript = ""
                if !self.wasListeningBeforeDictation {
                    self.overlay.hide()
                }
                return
            }

            if self.optionHoldDictatesText {
                // Optional Wispr-Flow text-dictation mode: clean & paste into active cursor
                self.overlay.state.liveTranscript = HercaiL10n.t("Dikte düzenleniyor...", lang: self.preferredLanguage)
                let polished = await self.polishDictationText(finalSpoken)
                guard !polished.isEmpty else {
                    if !self.wasListeningBeforeDictation { self.overlay.hide() }
                    return
                }
                await self.executor.pasteTextPreservingClipboard(polished)
                self.overlay.state.liveTranscript = HercaiL10n.t("Dikte yazıldı", lang: self.preferredLanguage)
                self.timeline.append(TimelineItem(kind: .action(icon: "waveform.and.mic"), title: "Dikte: \"\(polished)\""))
                self.log("Dikte", polished)

                try? await Task.sleep(for: .milliseconds(750))
                if !self.isDictating && !self.wasListeningBeforeDictation && !self.agentState.isBusy {
                    self.overlay.hide()
                }
            } else {
                // Default Push-to-Talk Hercai Command mode: immediately execute spoken command on release!
                self.overlay.state.liveTranscript = finalSpoken
                self.log("Bas-Konuş Komut", "\"\(finalSpoken)\"")
                self.runPrompt(finalSpoken)
            }
        }
    }

    private func polishDictationText(_ raw: String) async -> String {
        let localClean = SmartDictationCleaner.cleanLocal(raw)
        guard dictationAICleanup else { return localClean }
        let words = localClean.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 4 else { return localClean }

        // Optional ultra-fast AI punctuation/filler cleanup when an OpenAI-compatible API provider is configured
        let candidatePID: ProviderID = enableDualModelRouter ? fastProviderID : providers.activeProviderID
        guard candidatePID.requiresAPIKey, providers.isConfigured(candidatePID) else {
            return localClean
        }
        let cfg = providers.settings(for: candidatePID)
        guard let baseURL = URL(string: cfg.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              !cfg.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return localClean
        }
        let model = cfg.modelID.isEmpty ? (candidatePID.presetModels.first ?? "") : cfg.modelID
        guard !model.isEmpty else { return localClean }

        var req = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.timeoutInterval = 3.5
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(cfg.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")

        var body: [String: Any] = [
            "model": model,
            "temperature": 0.0,
            "max_tokens": 256,
            "messages": [
                [
                    "role": "system",
                    "content": "Clean spoken dictation text: remove filler words (şey, ııı, yani, um, uh), fix spelling and punctuation, keep exact meaning and original language. Return ONLY the cleaned text, no quotes or commentary."
                ],
                ["role": "user", "content": localClean]
            ]
        ]
        if baseURL.host?.lowercased().contains("cerebras") == true && model.lowercased().contains("qwen") {
            body["disable_reasoning"] = true
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return localClean }
        req.httpBody = bodyData

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let content = try? OpenAICompatibleOmniEngine.extractMessageContent(from: data) else {
                return localClean
            }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? localClean : trimmed
        } catch {
            return localClean
        }
    }

    public func openTerminalLogin(command: String) {
        let script = """
        tell application "Terminal"
            activate
            do script "\(command)"
        end tell
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        try? proc.run()
    }

    public func startLocalServerIfPossible() async {
        guard let model = modelHub.activeOmniModel else { return }
        if case .installed(let dir) = modelHub.states[model.id], model.runtime == .llamaCpp {
            log("Sunucu", "\(model.name) yerel sunucusu başlatılıyor...")
            await localServer.start(model: model, modelDirectory: dir)
            log("Sunucu", localServer.status.displayText)
        }
    }

    public func shutdown() {
        stopMouseTakeoverMonitor()
        speechOutput.stop()
        audio.stop()
        liveSpeech.stop()
        overlay.hide()
        localServer.stop()
        Task { await SubscriptionWarmSessionManager.shared.stopAll() }
    }

    /// Automatically suspends microphone listening while Hercai is thinking or acting so it never
    /// hears background noise or interrupts itself mid-task, then resumes cleanly once finished.
    private func setVoiceListeningPaused(_ paused: Bool) {
        liveSpeech.setPaused(paused)
        audio.setPaused(paused)
    }

    private func executeAgentLoop(userPrompt: String, token: UUID) async {
        // Hardware-pause microphone immediately while processing this command
        setVoiceListeningPaused(true)
        startMouseTakeoverMonitor()
        defer {
            // Only clean up shared loop state if a newer task hasn't superseded this run
            if activeLoopToken == token {
                stopMouseTakeoverMonitor()
                activeLoopTask = nil
                pendingSteeringInstructions.removeAll()
                if case .error = agentState {
                    // Preserve error badge state briefly while error banner auto-clears
                } else {
                    agentState = isVoiceListening ? .listening : .idle
                }
                // Resume microphone cleanly after a short 450ms cooldown (or after TTS finishes)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard let self,
                          self.activeLoopToken == token,
                          !self.speechOutput.isSpeaking,
                          self.activeLoopTask == nil,
                          !self.agentState.isBusy else { return }
                    self.setVoiceListeningPaused(false)
                }
            }
        }

        // 0. Personal & Skill Routines (instant single-phrase automation, zero LLM wait!)
        let initialContext = await buildUnifiedScreenContext(includeScreenshotIfAllowed: false)
        let allRoutines = routines + skills.enabledSkillRoutines()
        if let matchedRoutine = allRoutines.first(where: { $0.matches(command: userPrompt) }) {
            await executeRoutineSteps(matchedRoutine, context: initialContext)
            return
        }

        // 1. Instant sub-50ms deterministic router for unambiguous everyday commands (zero LLM wait!)
        if let fastActions = Self.detectDirectIntent(from: userPrompt, context: initialContext), !fastActions.isEmpty {
            let isDirectSkipAd = fastActions.count == 1 && fastActions.first == .domClick(query: "__skip_ad__")
            var allFastSucceeded = true
            var lastFastOutcome = ""
            var lastFastAction: AgentAction? = nil
            for action in fastActions {
                if Task.isCancelled { return }
                agentState = .acting(action.localizedSummary(language: preferredLanguage))
                do {
                    let outcome = try await executor.execute(action, in: initialContext)
                    lastFastOutcome = outcome
                    lastFastAction = action
                    overlay.state.liveTranscript = outcome
                    if case .pressShortcut = action {
                        // Shortcut keycap box is already shown by executor callback
                    } else {
                        overlay.showCursorReply(outcome)
                    }
                    timeline.append(TimelineItem(kind: .action(icon: "bolt.fill"), title: outcome))
                    log("Hızlı", outcome)
                } catch {
                    if isDirectSkipAd {
                        // Never fall through to LLM to hallucinate clicking `#reklam` when Skip button isn't actually present!
                        let msg = error.localizedDescription
                        overlay.flashCursorError()
                        overlay.state.liveTranscript = msg
                        overlay.showCursorReply(msg)
                        timeline.append(TimelineItem(kind: .error, title: msg))
                        log("Reklam Atla", msg)
                        speakReplyIfEnabled(msg)
                        return
                    }
                    log("Bilgi", "Hızlı yol atlandı, modele geçiliyor: \(error.localizedDescription)")
                    allFastSucceeded = false
                    break
                }
            }
            if allFastSucceeded {
                overlay.flashCursorSuccess()
                if let action = lastFastAction, !lastFastOutcome.isEmpty {
                    let friendly = Self.friendlyFastOutcome(for: action, rawOutcome: lastFastOutcome, language: preferredLanguage)
                    speakReplyIfEnabled(friendly)
                } else if !lastFastOutcome.isEmpty {
                    speakReplyIfEnabled(lastFastOutcome)
                }
                return
            }
        }

        // Auto-start local llama-server only when Local provider is active
        if providers.activeProviderID == .localLlama,
           let activeModel = modelHub.activeOmniModel,
           activeModel.runtime == .llamaCpp,
           !localServer.status.isRunning {
            if case .installed(let dir) = modelHub.states[activeModel.id], localServer.hasLlamaServer {
                agentState = .thinking
                overlay.state.liveTranscript = HercaiL10n.t("Yerel model başlatılıyor...", lang: preferredLanguage)
                await localServer.start(model: activeModel, modelDirectory: dir)
            } else if !localServer.hasLlamaServer {
                let msg = "Yerel model sunucusu (`llama-server`) kurulu değil. Kurulum'dan kurun veya Codex/Antigravity CLI seçin."
                agentState = .error(msg)
                timeline.append(TimelineItem(kind: .error, title: msg))
                log("Sunucu", msg)
                return
            } else {
                let msg = "\(activeModel.name) henüz indirilmedi."
                agentState = .error(msg)
                timeline.append(TimelineItem(kind: .error, title: msg))
                log("Model", msg)
                return
            }
        }

        let maxSteps = 12
        var stepFeedback: [String] = []
        let isVisualDrawing = Self.isVisualDrawingTask(prompt: userPrompt, context: initialContext)
        let wantsVideoOpen = Self.requestsOpeningAVideo(userPrompt)
        var executedAnyDrawingAction = false
        var executedAnyVideoClick = false
        var prematureDoneNudges = 0
        let isOnBrowserPage = initialContext.browserURL != nil
            || ["Safari", "Google Chrome", "Arc", "Brave Browser", "Microsoft Edge", "Firefox"].contains(initialContext.appName)
        let needsInitialVisualGrounding = isVisualDrawing
            || Self.mentionsVisualContext(userPrompt)
            || isOnBrowserPage
            || initialContext.elements.count < 12
        var pendingScreenshotForNextStep = needsInitialVisualGrounding
        var lastActionSignature: String? = nil
        var consecutiveRepeatCount = 0
        var consecutiveErrors = 0
        var consecutiveWaits = 0
        var emptyActionNudges = 0
        var transientModelRetries = 0
        var pivotAttempts = 0
        var failedOrNoOpMethods: [String] = []
        var previousFingerprint: String? = nil
        var previousStepInteractive = false
        var previousStepActionSummaries: [String] = []
        var lastSpokenText: String? = nil
        var steeringNotesAccumulated: [String] = []
        var activeOmniName = providers.activeProviderID.shortName

        // True Observe → Act → Verify + Self-Healing Strategy-Pivot loop (up to 12 steps).
        // Detects failed clicks, unchanged screens (no-ops), passive waits, and repeated actions,
        // automatically capturing a Set-of-Mark visual screenshot and forcing the model to pivot
        // to a DIFFERENT strategy instead of getting stuck waiting.
        for step in 1...maxSteps {
            if Task.isCancelled { return }
            agentState = .thinking
            if step > 1 {
                let stepWord = HercaiL10n.t("Adım", lang: preferredLanguage)
                overlay.state.liveTranscript = !failedOrNoOpMethods.isEmpty
                    ? "\(HercaiL10n.t("Farklı yöntem deneniyor...", lang: preferredLanguage)) (\(stepWord) \(step))"
                    : (pendingScreenshotForNextStep
                        ? "\(HercaiL10n.t("Görsel doğrulama", lang: preferredLanguage)) (\(stepWord) \(step))..."
                        : "\(HercaiL10n.t("Sonraki adım planlanıyor", lang: preferredLanguage)) (\(step)/\(maxSteps))...")
            }

            let desiredOverlayMode: VisualGroundingOverlayMode = isVisualDrawing ? .coordinateGrid : .setOfMark
            var context: ScreenContext
            if step == 1 && !pendingScreenshotForNextStep && zeroImageMode {
                context = initialContext
            } else {
                context = await buildUnifiedScreenContext(
                    includeScreenshotIfAllowed: true,
                    forceScreenshot: pendingScreenshotForNextStep,
                    visualOverlayMode: desiredOverlayMode
                )
            }
            var usedOnDemandImage = pendingScreenshotForNextStep
            pendingScreenshotForNextStep = false

            // Automatic Stuck / No-Op Detection:
            // If the previous step performed interactive UI actions (click/type/shortcut/wait/open)
            // yet the screen fingerprint did NOT change at all, capture a fresh Set-of-Mark screenshot
            // immediately and force a Strategy Pivot so Hercai never sits stuck waiting!
            let currentFingerprint = context.stateFingerprint
            if step > 1,
               previousStepInteractive,
               !isVisualDrawing,
               let prevFP = previousFingerprint,
               prevFP == currentFingerprint {
                pivotAttempts += 1
                let stalledDesc = previousStepActionSummaries.isEmpty ? "önceki hamle" : previousStepActionSummaries.joined(separator: " + ")
                let noOpNote = "NO VISIBLE EFFECT on screen after [\(stalledDesc)] — screen stayed identical."
                failedOrNoOpMethods.append(noOpNote)
                stepFeedback.append("Step \(step - 1) VERIFY: \(noOpNote)")
                log("Strateji Değişimi", "Önceki hamle ekranda etki yaratmadı (\(stalledDesc)) — farklı yöntem deneniyor.")
                overlay.state.liveTranscript = HercaiL10n.t("Farklı yöntem deneniyor...", lang: preferredLanguage)

                if pivotAttempts >= 5 {
                    let msg = "Farklı yöntemler denendi ama ekran yanıt vermedi."
                    overlay.flashCursorError()
                    overlay.state.liveTranscript = msg
                    overlay.showCursorReply(msg)
                    timeline.append(TimelineItem(kind: .error, title: msg))
                    lastSpokenText = msg
                    break
                }

                // Upgrade blindly-observed step to a fresh Set-of-Mark screenshot right now so the model SEES what's blocking it
                if context.jpegData == nil && permissions.status.screenRecording {
                    context = await buildUnifiedScreenContext(
                        includeScreenshotIfAllowed: true,
                        forceScreenshot: true,
                        visualOverlayMode: .setOfMark
                    )
                    usedOnDemandImage = true
                }
            }
            previousFingerprint = currentFingerprint
            previousStepInteractive = false
            previousStepActionSummaries.removeAll()

            overlay.state.isPrivacyMasked = context.isPrivacyMasked
            let src = context.perceptionSources.joined(separator: "+")
            log("Hedef", "Adım \(step): \(context.appName) (\(context.elements.count) öğe · \(src))")
            lastContext = context

            // Drain any live mid-task steering instructions queued while the previous step was running
            if !pendingSteeringInstructions.isEmpty {
                steeringNotesAccumulated.append(contentsOf: pendingSteeringInstructions)
                pendingSteeringInstructions.removeAll()
            }
            let steeringBlock: String = steeringNotesAccumulated.isEmpty
                ? ""
                : "\n\nLIVE USER STEERING (override/adjust your plan immediately):\n" + steeringNotesAccumulated.map { "- \($0)" }.joined(separator: "\n")

            let targetLangName = HercaiL10n.englishLanguageName(for: preferredLanguage)
            var extrasBlock = "\n\nPreferred response language: \(targetLangName). STRICT: You MUST write `spokenReply`, `done.summary`, and any user-facing text in \(targetLangName)."
            if let skillHints = skills.activeInstructions(for: userPrompt) {
                extrasBlock += "\n\nActive Skill Guidelines:\n\(skillHints)"
            }
            if !discoveredMCPTools.isEmpty {
                let mcpLines = discoveredMCPTools.prefix(12).map { "- server=\"\($0.serverName)\" tool=\"\($0.toolName)\": \($0.description)" }.joined(separator: "\n")
                extrasBlock += "\n\nAvailable Local MCP Tools (use callMCPTool):\n\(mcpLines)"
            }
            if !availableShortcuts.isEmpty {
                let scList = availableShortcuts.prefix(15).joined(separator: ", ")
                extrasBlock += "\n\nInstalled macOS Shortcuts (use runShortcut): \(scList)"
            }

            let stepPrompt: String
            if step == 1 {
                let drawingHint = isVisualDrawing
                    ? "\n\n[Professional Vector Drawing Task] On Excalidraw/Figma/tldraw/Miro/Freeform, ALWAYS emit `drawSVG` with a rich, studio-grade, multi-layered `<svg viewBox=\"0 0 800 450\">...</svg>` (20–40 clean, colorful, well-proportioned layered vector shapes tailored specifically to what the user requested: background sky/ground/shadows, primary structures, vibrant fills, clean strokes, and recognizable details). Hercai automatically converts your `<svg>` into native editable multi-colored Excalidraw vector elements and pastes it onto the canvas! Do NOT emit `done` or empty actions on Step 1 — emit `drawSVG` immediately."
                    : ""
                stepPrompt = userPrompt + drawingHint + steeringBlock + extrasBlock
            } else {
                let historyBlock = stepFeedback.suffix(6).joined(separator: "\n")
                let visualNote: String
                if isVisualDrawing && usedOnDemandImage {
                    visualNote = "If a live screenshot of your rendered drawing is attached, visually inspect the composition, proportions, colors, and details: if it looks clean and complete, return `done`; if anything is broken or missing, undo (`[\"cmd\",\"z\"]`) and paste an upgraded `drawSVG`. If you are a text-only model without an attached image and Step 1 `drawSVG` already succeeded with rich elements, return `done` now."
                } else if usedOnDemandImage {
                    visualNote = "A fresh Set-of-Mark annotated screenshot (with numbered `[id]` badges stamped on elements) is attached. Use the exact visible badge ID or `@(x,y)` coordinates to complete the goal cleanly."
                } else {
                    visualNote = "The screen context above reflects the updated state after your previous actions."
                }
                let pivotBlock: String = failedOrNoOpMethods.isEmpty ? "" : """

                ⚠️ STRATEGY PIVOT REQUIRED — The following attempt(s) FAILED or had NO VISIBLE EFFECT:
                \(failedOrNoOpMethods.suffix(4).map { "- \($0)" }.joined(separator: "\n"))
                DO NOT repeat those same actions and DO NOT just emit `wait`! Switch to a COMPLETELY DIFFERENT approach right now:
                - If `clickElement`/`domClick` missed or had no effect -> use `clickPoint(x, y)` from the attached Set-of-Mark screenshot, OR keyboard shortcuts (`cmd+l`, `/`, `tab`, `return`, `space`), OR direct `openURL` navigation (e.g. direct search URL), OR `scroll`.
                - If `domType`/`typeText` didn't enter text -> focus the exact input via `clickPoint` (or `cmd+l`/`/`), then `typeText` + `["return"]`.
                - If a dialog/app isn't responding -> try `openApp`, `openURL`, `systemControl`, or `runShell`.
                """
                stepPrompt = """
                Original user goal: \(userPrompt)\(steeringBlock)\(extrasBlock)

                [Observe -> Act -> Verify | Step \(step)/\(maxSteps)]
                Completed so far:
                \(historyBlock)
                \(visualNote)\(pivotBlock)
                If the user's goal is now complete, return {"actions":[{"type":"done","summary":"..."}]}. Otherwise return only the next needed action(s) using a working method.
                """
            }

            let adaptiveEffort: String? = (isVisualDrawing || consecutiveErrors > 0 || pivotAttempts > 0 || Self.looksLikeMultiStepRequest(userPrompt))
                ? "medium"
                : nil
            let routed = resolveRoutedEngine(
                prompt: userPrompt,
                step: step,
                hasScreenshot: usedOnDemandImage || context.jpegData != nil,
                previousStepFailed: consecutiveErrors > 0 || pivotAttempts > 0,
                reasoningEffortOverride: adaptiveEffort
            )
            let omni = routed.engine
            activeOmniName = omni.engineName
            let stepDetailLabel = enableDualModelRouter
                ? "Adım \(step) · \(routed.tier.displayBadge) (\(routed.providerID.shortName))"
                : "Adım \(step)"

            do {
                let turn = try await omni.planNextStep(
                    userPrompt: stepPrompt,
                    screenContext: context,
                    history: history
                )
                if Task.isCancelled { return }

                if let trace = turn.trace {
                    timeline.append(TimelineItem(
                        kind: .aiExchange(trace),
                        title: "\(trace.providerName) · \(trace.modelName)",
                        detail: stepDetailLabel,
                        trace: trace
                    ))
                }

                let hasExecutableActions = turn.actions.contains { action in
                    switch action {
                    case .done, .speak: return false
                    default: return true
                    }
                }

                // If there are no executable actions (pure conversation / reply), show the reply immediately.
                // Otherwise, WAIT until the actions actually succeed so Hercai NEVER says "Reklam geçildi"
                // when a click failed or missed!
                if !hasExecutableActions, let reply = turn.spokenReply, !reply.isEmpty {
                    lastSpokenText = reply
                    overlay.state.liveTranscript = reply
                    overlay.showCursorReply(reply)
                    timeline.append(TimelineItem(kind: .assistant, title: reply, detail: turn.thought))
                    log("Hercai", reply)
                    history.append(AgentTurn(role: "assistant", content: reply))
                }

                if turn.actions.isEmpty {
                    // Never silently stall mid-task (or on a drawing/video-open task where the model returned empty actions)!
                    if (step > 1 || wantsVideoOpen || (isVisualDrawing && !executedAnyDrawingAction)) && emptyActionNudges < 2 {
                        emptyActionNudges += 1
                        let nudgeMsg: String
                        if isVisualDrawing {
                            nudgeMsg = "You returned no drawing actions yet. You MUST emit a `drawSVG` action with a rich `<svg viewBox=\"0 0 800 450\">...</svg>` right now!"
                        } else if wantsVideoOpen && !executedAnyVideoClick {
                            nudgeMsg = "You returned empty actions before opening the video! Inspect the current search/page elements, ignore Sponsored ads and Shorts, scroll gently (`deltaY: -6`) if needed, and click the regular video right now."
                        } else {
                            nudgeMsg = "Empty action response — must execute a concrete alternative action or call done."
                        }
                        stepFeedback.append("Step \(step): \(nudgeMsg)")
                        failedOrNoOpMethods.append(nudgeMsg)
                        if permissions.status.screenRecording {
                            pendingScreenshotForNextStep = true
                        }
                        continue
                    }
                    break
                }

                var finished = false
                var needsWebLoadSettle = false
                var needsLongSettle = false
                var needsShortSettle = false
                var requestedScreenshotNow = false
                var executedOnlyTerminalActions = !turn.actions.isEmpty
                var stepHadFailure = false

                for action in turn.actions {
                    if Task.isCancelled { return }

                    if case .done(let summary) = action {
                        // Guard 1: on a visual drawing task, never accept a premature Step 1 `done` before ANY drawing action executed!
                        if isVisualDrawing && !executedAnyDrawingAction && emptyActionNudges < 1 {
                            emptyActionNudges += 1
                            let nudgeMsg = "Premature `done` before drawing! Emit `drawSVG` with a rich `<svg viewBox=\"0 0 800 450\">...</svg>` right now."
                            stepFeedback.append("Step \(step): \(nudgeMsg)")
                            failedOrNoOpMethods.append(nudgeMsg)
                            stepHadFailure = true
                            break
                        }
                        // Guard 2: if user asked to OPEN A VIDEO (e.g. "Orkun Işıtmak'ın en son videosunu aç")
                        // and the model only searched/navigated to a search results page without clicking a video yet,
                        // reject the premature `done` and keep going so Hercai actually clicks the regular video!
                        let curURL = context.browserURL?.lowercased() ?? ""
                        let alreadyWatching = curURL.contains("youtube.com/watch") || curURL.contains("youtu.be/")
                        if wantsVideoOpen && !executedAnyVideoClick && !alreadyWatching && prematureDoneNudges < 2 {
                            prematureDoneNudges += 1
                            let nudgeMsg = "Premature `done`! You only searched/navigated so far — the video is NOT playing yet. Wait for the results, skip Sponsored ads & Shorts, scroll gently (`deltaY: -6`) if needed, and CLICK the regular horizontal video right now!"
                            stepFeedback.append("Step \(step): \(nudgeMsg)")
                            failedOrNoOpMethods.append(nudgeMsg)
                            needsWebLoadSettle = true
                            if permissions.status.screenRecording {
                                pendingScreenshotForNextStep = true
                            }
                            stepHadFailure = true
                            break
                        }
                        if !stepHadFailure {
                            let finalText = (turn.spokenReply?.isEmpty == false) ? turn.spokenReply! : summary
                            if !finalText.isEmpty && lastSpokenText != finalText {
                                lastSpokenText = finalText
                                overlay.state.liveTranscript = finalText
                                overlay.showCursorReply(finalText)
                                timeline.append(TimelineItem(kind: .assistant, title: finalText, detail: turn.thought))
                                log("Hercai", finalText)
                                history.append(AgentTurn(role: "assistant", content: finalText))
                            }
                            log("Tamamlandı", summary)
                        }
                        finished = true
                        break
                    }

                    if case .requestScreenshot(let reason) = action {
                        let label = reason.isEmpty ? "Görsel inceleme için ekran görüntüsü alınıyor" : "Ekran görüntüsü: \(reason)"
                        if !permissions.status.screenRecording {
                            let warn = "Ekran Kaydı izni olmadığı için ekran görüntüsü alınamadı."
                            timeline.append(TimelineItem(kind: .error, title: warn))
                            log("İzin", warn)
                            finished = true
                            break
                        }
                        pendingScreenshotForNextStep = true
                        requestedScreenshotNow = true
                        timeline.append(TimelineItem(kind: .action(icon: "camera.viewfinder"), title: label))
                        log("Görsel", label)
                        stepFeedback.append("Step \(step): Captured on-demand screenshot (\(reason.isEmpty ? "visual check" : reason))")
                        break
                    }

                    // Repeat-action interceptor: instead of passively quitting on the first repeat,
                    // block the duplicate action and force an immediate visual Strategy Pivot!
                    let isDrawingAction: Bool = {
                        switch action {
                        case .drawPath, .drawStrokes, .drawShape, .drawSVG: return true
                        default: return false
                        }
                    }()
                    let isScrollAction: Bool = {
                        if case .scroll = action { return true }
                        return false
                    }()
                    if !isDrawingAction {
                        let sig = action.summary
                        if sig == lastActionSignature {
                            consecutiveRepeatCount += 1
                            // Scrolling multiple times down a long feed (e.g. YouTube past ads/Shorts) is completely valid!
                            let allowedRepeats = isScrollAction ? 4 : 0
                            if consecutiveRepeatCount > allowedRepeats {
                                pivotAttempts += 1
                                let blockedMsg = "BLOCKED DUPLICATE ACTION: '\(sig)' was already tried — YOU MUST USE A DIFFERENT METHOD NOW!"
                                failedOrNoOpMethods.append(blockedMsg)
                                stepFeedback.append("Step \(step): \(blockedMsg)")
                                log("Strateji Değişimi", "Tekrarlanan hamle engellendi (\(sig)) — farklı yöntem isteniyor.")
                                if pivotAttempts >= 5 || consecutiveRepeatCount >= allowedRepeats + 3 {
                                    let msg = "Aynı yöntem sonuç vermediği için işlem durduruldu."
                                    overlay.flashCursorError()
                                    overlay.state.liveTranscript = msg
                                    timeline.append(TimelineItem(kind: .error, title: msg))
                                    finished = true
                                    break
                                }
                                stepHadFailure = true
                                if permissions.status.screenRecording {
                                    pendingScreenshotForNextStep = true
                                }
                                break
                            }
                        } else {
                            lastActionSignature = sig
                            consecutiveRepeatCount = 0
                        }
                    }

                    let needsApproval = permissionMode.requiresApproval(for: action.riskLevel)
                    if needsApproval {
                        let approved = await requestUserApproval(for: action, in: context)
                        if !approved {
                            timeline.append(TimelineItem(kind: .error, title: "Reddedildi: \(action.summary)"))
                            log("Güvenlik", "Aksiyon reddedildi: \(action.summary)")
                            finished = true
                            break
                        }
                    }

                    agentState = .acting(action.localizedSummary(language: preferredLanguage))
                    do {
                        let outcome: String
                        if case .drawSVG(let svg, let width, let height) = action {
                            outcome = try await executor.executeDrawSVG(
                                svg: svg,
                                width: width,
                                height: height,
                                in: context,
                                userPrompt: userPrompt
                            )
                        } else {
                            outcome = try await executor.execute(action, in: context)
                        }
                        consecutiveErrors = 0
                        if isDrawingAction {
                            executedAnyDrawingAction = true
                        }
                        stepFeedback.append("Step \(step): OK — \(outcome)")
                        timeline.append(TimelineItem(kind: .action(icon: "checkmark.circle.fill"), title: outcome))
                        log("Aksiyon", outcome)

                        switch action {
                        case .openURL(let url, _):
                            needsWebLoadSettle = true
                            executedOnlyTerminalActions = false
                            previousStepInteractive = true
                            previousStepActionSummaries.append(action.summary)
                            consecutiveWaits = 0
                            if url.lowercased().contains("youtube.com/watch") || url.lowercased().contains("youtu.be/") {
                                executedAnyVideoClick = true
                            }
                            if permissions.status.screenRecording {
                                pendingScreenshotForNextStep = true
                            }
                        case .openApp:
                            needsLongSettle = true
                            executedOnlyTerminalActions = false
                            previousStepInteractive = true
                            previousStepActionSummaries.append(action.summary)
                            consecutiveWaits = 0
                        case .drawPath, .drawStrokes, .drawShape, .drawSVG:
                            needsShortSettle = true
                            executedOnlyTerminalActions = false
                            consecutiveWaits = 0
                            if permissions.status.screenRecording {
                                // Automatically capture a fresh screenshot on the next step so the AI visually inspects its own drawing!
                                pendingScreenshotForNextStep = true
                            }
                        case .wait:
                            needsShortSettle = true
                            executedOnlyTerminalActions = false
                            previousStepInteractive = true
                            previousStepActionSummaries.append(action.summary)
                            consecutiveWaits += 1
                            if consecutiveWaits >= 2 {
                                failedOrNoOpMethods.append("Passive wait had no effect — stop waiting and take an active alternative action!")
                                if permissions.status.screenRecording {
                                    pendingScreenshotForNextStep = true
                                }
                            }
                        case .hoverPoint:
                            needsShortSettle = true
                            executedOnlyTerminalActions = false
                            previousStepInteractive = true
                            previousStepActionSummaries.append(action.summary)
                            consecutiveWaits = 0
                            // Hovering reveals hidden UI (video player scrub bars, hover menus, card buttons) -> capture fresh Set-of-Mark screenshot!
                            if permissions.status.screenRecording {
                                pendingScreenshotForNextStep = true
                            }
                        case .scroll:
                            needsShortSettle = true
                            executedOnlyTerminalActions = false
                            previousStepInteractive = true
                            previousStepActionSummaries.append(action.summary)
                            consecutiveWaits = 0
                            // Capture a fresh Set-of-Mark screenshot after scrolling so the model immediately SEES newly revealed videos/items!
                            if permissions.status.screenRecording {
                                pendingScreenshotForNextStep = true
                            }
                        case .domType(_, _, let submit):
                            if submit {
                                // Submitting a browser search (YouTube/Google) needs full SPA render time + fresh screenshot!
                                needsWebLoadSettle = true
                                if permissions.status.screenRecording {
                                    pendingScreenshotForNextStep = true
                                }
                            } else {
                                needsShortSettle = true
                            }
                            executedOnlyTerminalActions = false
                            previousStepInteractive = true
                            previousStepActionSummaries.append(action.summary)
                            consecutiveWaits = 0
                        case .pressShortcut(let keys):
                            let isSubmitKey = keys.contains { k in
                                let lk = k.lowercased()
                                return lk == "return" || lk == "enter"
                            }
                            if isSubmitKey && isOnBrowserPage {
                                needsWebLoadSettle = true
                                if permissions.status.screenRecording {
                                    pendingScreenshotForNextStep = true
                                }
                            } else {
                                needsShortSettle = true
                            }
                            executedOnlyTerminalActions = false
                            previousStepInteractive = true
                            previousStepActionSummaries.append(action.summary)
                            consecutiveWaits = 0
                        case .clickElement, .clickPoint, .doubleClickPoint, .domClick:
                            needsShortSettle = true
                            executedOnlyTerminalActions = false
                            previousStepInteractive = true
                            previousStepActionSummaries.append(action.summary)
                            consecutiveWaits = 0
                            // Mark video click ONLY if we're already on a video list/search/channel page (not clicking search box)
                            if wantsVideoOpen {
                                let clickedSearch = { () -> Bool in
                                    switch action {
                                    case .clickElement(_, let lbl):
                                        let l = (lbl ?? "").lowercased()
                                        return l.contains("ara") || l.contains("search") || l.contains("kanal") || l.contains("channel") || l.contains("videolar") || l.contains("videos")
                                    case .domClick(let q):
                                        let l = q.lowercased()
                                        return l.contains("ara") || l.contains("search") || l.contains("kanal") || l.contains("channel") || l.contains("videolar") || l.contains("videos")
                                    default:
                                        return false
                                    }
                                }()
                                if !clickedSearch {
                                    executedAnyVideoClick = true
                                }
                            }
                            if isOnBrowserPage && permissions.status.screenRecording {
                                pendingScreenshotForNextStep = true
                            }
                        case .drag, .seekVideo, .typeText:
                            needsShortSettle = true
                            executedOnlyTerminalActions = false
                            previousStepInteractive = true
                            previousStepActionSummaries.append(action.summary)
                            consecutiveWaits = 0
                        case .systemControl, .createNote, .createReminder, .runShortcut, .draftMail, .createCalendarEvent, .findFiles, .callMCPTool, .speak, .highlightElement, .runShell:
                            consecutiveWaits = 0
                        case .done, .requestScreenshot:
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(55))
                    } catch {
                        stepHadFailure = true
                        consecutiveErrors += 1
                        pivotAttempts += 1
                        let errMsg = error.localizedDescription
                        overlay.flashCursorError()
                        let failNote = "FAILED [\(action.summary)] — \(errMsg)"
                        stepFeedback.append("Step \(step): \(failNote)")
                        failedOrNoOpMethods.append(failNote)
                        log("Aksiyon Hatası", errMsg)
                        if case ActionExecutionError.accessibilityPermissionMissing = error {
                            timeline.append(TimelineItem(kind: .error, title: errMsg))
                            finished = true
                            break
                        }
                        if consecutiveErrors >= 4 || pivotAttempts >= 5 {
                            overlay.state.liveTranscript = errMsg
                            overlay.showCursorReply(errMsg)
                            timeline.append(TimelineItem(kind: .error, title: errMsg))
                            lastSpokenText = errMsg
                            finished = true
                            break
                        }
                        // Automatically capture a fresh Set-of-Mark screenshot on the next step so the AI visually sees what went wrong and pivots to a different method!
                        overlay.state.liveTranscript = HercaiL10n.t("Farklı yöntem deneniyor...", lang: preferredLanguage)
                        if permissions.status.screenRecording {
                            pendingScreenshotForNextStep = true
                        }
                        break
                    }
                }

                // Now that all executable actions in this turn actually succeeded, present the model's reply!
                if hasExecutableActions && !stepHadFailure {
                    if finished {
                        overlay.flashCursorSuccess()
                    }
                    if let reply = turn.spokenReply, !reply.isEmpty, lastSpokenText != reply {
                        lastSpokenText = reply
                        overlay.state.liveTranscript = reply
                        overlay.showCursorReply(reply)
                        timeline.append(TimelineItem(kind: .assistant, title: reply, detail: turn.thought))
                        log("Hercai", reply)
                        history.append(AgentTurn(role: "assistant", content: reply))
                    }
                }

                if !pendingSteeringInstructions.isEmpty {
                    // User steered mid-turn — stay in the loop so the next step executes the redirection immediately!
                    finished = false
                    continue
                }
                if finished {
                    break
                }
                if requestedScreenshotNow {
                    continue
                }
                // Only stop early if the actions were inherently terminal (e.g., createNote, systemControl) AND not multi-step
                if executedOnlyTerminalActions && !Self.looksLikeMultiStepRequest(userPrompt) && consecutiveErrors == 0 {
                    break
                }

                // Wait for page navigation / app launch / Stage Manager transition before re-observing on next step
                if needsWebLoadSettle {
                    try? await Task.sleep(for: .milliseconds(1650))
                } else if needsLongSettle {
                    try? await Task.sleep(for: .milliseconds(1150))
                } else if needsShortSettle {
                    try? await Task.sleep(for: .milliseconds(550))
                }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                let errorMessage: String
                let errorTrace: AIExchangeTrace
                if let omniErr = error as? OmniEngineError {
                    errorMessage = omniErr.message
                    errorTrace = omniErr.trace
                } else {
                    errorMessage = error.localizedDescription
                    let activePID = providers.activeProviderID
                    let activeModel = providers.settings(for: activePID).modelID
                    errorTrace = AIExchangeTrace(
                        providerName: activePID.displayName,
                        modelName: activeModel,
                        endpointOrCommand: activeOmniName,
                        requestText: stepPrompt,
                        responseText: error.localizedDescription,
                        statusCode: nil,
                        durationMs: 0,
                        isError: true
                    )
                }
                let lowerErr = errorMessage.lowercased()
                let isAuthOrMissing = lowerErr.contains("401") || lowerErr.contains("403")
                    || lowerErr.contains("api key") || lowerErr.contains("bulunamadı") || lowerErr.contains("kurulu değil")
                if transientModelRetries < 1 && !isAuthOrMissing {
                    transientModelRetries += 1
                    log("Yeniden Deneme", "Model çağrısı aksadı (\(errorMessage)) — otomatik tekrar deneniyor...")
                    overlay.state.liveTranscript = HercaiL10n.t("Tekrar deneniyor...", lang: preferredLanguage)
                    timeline.append(TimelineItem(
                        kind: .aiExchange(errorTrace),
                        title: "\(errorTrace.providerName) · Yeniden deneniyor",
                        detail: errorMessage,
                        trace: errorTrace
                    ))
                    try? await Task.sleep(for: .milliseconds(700))
                    continue
                }

                agentState = .error(errorMessage)
                overlay.flashCursorError()
                overlay.state.liveTranscript = String(errorMessage.prefix(90))
                timeline.append(TimelineItem(
                    kind: .error,
                    title: errorMessage,
                    detail: "\(errorTrace.providerName) · \(errorTrace.modelName)",
                    trace: errorTrace
                ))
                log("Model Hatası", errorMessage)
                // Clear error state cleanly after 3.2s so cursor mood doesn't stay stuck red while listening resumes
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(3200))
                    guard let self else { return }
                    if case .error = self.agentState {
                        self.agentState = self.isVoiceListening ? .listening : .idle
                        if self.overlay.state.liveTranscript == String(errorMessage.prefix(90)) {
                            self.overlay.state.liveTranscript = ""
                        }
                    }
                    if self.isVoiceListening && self.activeLoopTask == nil && !self.speechOutput.isSpeaking && !self.agentState.isBusy {
                        self.setVoiceListeningPaused(false)
                    }
                }
                return
            }
        }

        if let spoken = lastSpokenText, !spoken.isEmpty {
            speakReplyIfEnabled(spoken)
        }
        agentState = isVoiceListening ? .listening : .idle
    }

    private func requestUserApproval(for action: AgentAction, in context: ScreenContext) async -> Bool {
        agentState = .awaitingApproval(action)
        pendingApprovalAction = action

        // Glide the AI cursor right to the action's target point (when known) so the user sees
        // exactly what Hercai wants to touch while the clickable "Onaylıyor musun?" card pops beside it!
        var targetPoint: CGPoint? = nil
        switch action {
        case .clickElement(let id, _):
            if let el = context.elements.first(where: { $0.id == id }) {
                targetPoint = el.center
                overlay.showHighlight(axRect: el.rect, label: el.label)
            }
        case .clickPoint(let x, let y), .doubleClickPoint(let x, let y), .hoverPoint(let x, let y):
            targetPoint = executor.denormalize(x: x, y: y, screenSize: context.screenSize, displayFrame: context.displayFrame)
        case .drag(let fx, let fy, _, _):
            targetPoint = executor.denormalize(x: fx, y: fy, screenSize: context.screenSize, displayFrame: context.displayFrame)
        default:
            break
        }
        if let targetPoint {
            await overlay.glideAICursor(to: targetPoint, label: "Onay Bekliyor")
        }
        overlay.showCursorApproval(for: action, at: targetPoint ?? overlay.state.cursorPoint)
        overlay.state.liveTranscript = "Onaylıyor musun? \(action.summary)"

        let approved = await withCheckedContinuation { continuation in
            self.approvalContinuation = continuation
        }
        overlay.dismissCursorApproval()
        return approved
    }

    private static func looksLikeMultiStepRequest(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return [
            " ve ", " sonra ", " ardından ", " oradan ", " içinden ", " and ", " then ",
            "açıp ", "girip ", "aratıp ", "yazıp ", "tıklayıp ", "bulup ", "seçip ", "getirip ",
            "son video", "ilk video", "first video", "latest video", "kanalını", "kanalına", "videosunu",
            "dakika ", "saniye ", "sistem ayar", "system settings", "ekran kay",
            "screen recording", "erişilebilirlik", "iznini", "özelliğini kapat", "özelliğini aç"
        ].contains { lower.contains($0) }
    }

    private static func isVisualDrawingTask(prompt: String, context: ScreenContext) -> Bool {
        let lower = prompt.lowercased(with: Locale(identifier: "tr_TR"))
        let drawWords = ["çiz", "ciz", "draw", "sketch", "tasarla", "resim yap", "şekil yap", "diyagram"]
        if drawWords.contains(where: { lower.contains($0) }) {
            return true
        }
        let surface = ((context.browserURL ?? "") + " " + context.windowTitle + " " + context.appName).lowercased()
        let canvasApps = ["excalidraw", "tldraw", "figma", "freeform", "whiteboard", "miro", "paint"]
        return canvasApps.contains(where: { surface.contains($0) }) && lower.contains("yap")
    }

    /// Detects prompts explicitly asking to open/watch/play a video (e.g. "Orkun Işıtmak'ın en son videosunu aç")
    /// so Hercai never terminates prematurely right after typing the search query.
    public static func requestsOpeningAVideo(_ prompt: String) -> Bool {
        let lower = prompt.lowercased(with: Locale(identifier: "tr_TR"))
        let mentionsVideo = lower.contains("video") || lower.contains("bölüm") || lower.contains("izle")
        let mentionsOpen = lower.contains("aç") || lower.contains("ac") || lower.contains("izle")
            || lower.contains("oynat") || lower.contains("tıkla") || lower.contains("tikla")
            || lower.contains("play") || lower.contains("watch") || lower.contains("open")
        let isTimeScrubOnly = (lower.contains("dakika") || lower.contains("saniye") || lower.contains("sar")) && !lower.contains("son video")
        return mentionsVideo && mentionsOpen && !isTimeScrubOnly
    }

    private static func mentionsVisualContext(_ prompt: String) -> Bool {
        let lower = prompt.lowercased(with: Locale(identifier: "tr_TR"))
        return [
            "ekran", "gör", "bak", "resim", "foto", "nerede", "screen", "see", "look", "where", "hangi",
            "şu ", "bu ", "şunu", "bunu", "oradaki", "sağdaki", "soldaki", "üstteki", "alttaki",
            "video", "videoyu", "videosunu", "izle", "tıkla", "tikla", "bas", "seç", "ilk ", "son "
        ].contains { lower.contains($0) }
    }

    /// Ultra-fast (<50ms) deterministic intent router for everyday desktop commands.
    /// Complex, conversational, or ambiguous prompts seamlessly fall through to the active AI model.
    private static func detectDirectIntent(from prompt: String, context: ScreenContext) -> [AgentAction]? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        // 0. Instant native macOS system & Apple app commands (Volume, Media, Dark Mode, Notes, Reminders)
        if lower == "sesi aç" || lower == "sesi artır" || lower == "ses artır" || lower == "volume up" {
            return [.systemControl(command: "volume_up", value: 15)]
        }
        if lower == "sesi kıs" || lower == "sesi azalt" || lower == "ses kıs" || lower == "volume down" {
            return [.systemControl(command: "volume_down", value: 15)]
        }
        if lower == "sesi kapat" || lower == "sessiz" || lower == "sessize al" || lower == "mute" {
            return [.systemControl(command: "mute", value: nil)]
        }
        if lower == "sesi geri aç" || lower == "sessizden çık" || lower == "unmute" {
            return [.systemControl(command: "unmute", value: nil)]
        }
        if lower == "karanlık mod" || lower == "karanlık modu değiştir" || lower == "dark mode" {
            return [.systemControl(command: "dark_mode_toggle", value: nil)]
        }
        if lower == "karanlık modu aç" || lower == "dark mode on" {
            return [.systemControl(command: "dark_mode_on", value: nil)]
        }
        if lower == "aydınlık mod" || lower == "aydınlık modu aç" || lower == "karanlık modu kapat" || lower == "light mode" {
            return [.systemControl(command: "dark_mode_off", value: nil)]
        }
        if lower == "müziği durdur" || lower == "müziği başlat" || lower == "duraklat" || lower == "oynat" || lower == "play pause" {
            return [.systemControl(command: "media_play_pause", value: nil)]
        }
        if lower == "sonraki şarkı" || lower == "sonraki parça" || lower == "next track" {
            return [.systemControl(command: "media_next", value: nil)]
        }
        if lower == "önceki şarkı" || lower == "önceki parça" || lower == "previous track" {
            return [.systemControl(command: "media_prev", value: nil)]
        }
        if lower.hasPrefix("not al:") || lower.hasPrefix("not ekle:") {
            let content = String(trimmed.drop(while: { $0 != ":" }).dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                return [.createNote(title: String(content.prefix(40)), body: content)]
            }
        }
        if lower.hasPrefix("hatırlat:") || lower.hasPrefix("anımsatıcı:") || lower.hasPrefix("anımsatıcı ekle:") {
            let content = String(trimmed.drop(while: { $0 != ":" }).dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                return [.createReminder(title: content, due: nil)]
            }
        }

        // 0b. Instant YouTube / video Skip Ad ("reklamı geç", "reklamı atla", "skip ad")
        // Uses 3-layer verified detection: YouTube DOM -> Deep AX (depth 28) -> Accurate Window Apple Vision OCR
        let skipAdPhrases = [
            "reklamı geç", "reklami gec", "reklamı atla", "reklami atla",
            "reklam geç", "reklam atla", "reklamı geçer misin", "reklamı atlar mısın",
            "skip ad", "skip ads", "skip this ad"
        ]
        if !looksLikeMultiStepRequest(prompt),
           (lower == "skip" || lower == "atla" || skipAdPhrases.contains(where: { lower.contains($0) })) {
            return [.domClick(query: "__skip_ad__")]
        }

        // 0c. Instant in-tab / native video scrub ("videoda 8. dakikaya getir", "8 dakiyaya getir", "dakika 15'e getir", "08:30'a sar")
        let lowerURL = context.browserURL?.lowercased() ?? ""
        let lowerApp = context.appName.lowercased()
        let isVideoSurface = [
            "youtube.com/watch", "youtube.com/live", "youtube.com/shorts", "youtu.be",
            "twitch.tv", "vimeo.com", "kick.com", "netflix.com", "dailymotion.com",
            "disneyplus.com", "primevideo.com", "udemy.com", "coursera.org"
        ].contains(where: { lowerURL.contains($0) })
            || ["quicktime player", "iina", "vlc"].contains(where: { lowerApp.contains($0) })
        let mentionsTime = lower.contains("dakika") || lower.contains("dakiya") || lower.contains("dakka")
            || lower.contains("dk") || lower.contains("saniye") || lower.contains("minute")
            || lower.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression) != nil
        if isVideoSurface, mentionsTime,
           !lower.contains("kanal"), !lower.contains("son video"), !lower.contains("ara") {
            if let sec = parseTurkishTimestampSeconds(from: lower) {
                return [.seekVideo(seconds: sec)]
            }
        }

        // 1. Instant keyboard / browser shortcuts
        if lower == "yeni sekme" || lower == "yeni sekme aç" || lower == "new tab" {
            return [.pressShortcut(keys: ["cmd", "t"])]
        }
        if lower == "sekmeyi kapat" || lower == "close tab" {
            return [.pressShortcut(keys: ["cmd", "w"])]
        }
        if lower == "sayfayı yenile" || lower == "yenile" || lower == "refresh" || lower == "reload" {
            return [.pressShortcut(keys: ["cmd", "r"])]
        }
        if lower == "geri git" || lower == "go back" {
            return [.pressShortcut(keys: ["cmd", "["])]
        }
        if lower == "kopyala" || lower == "copy" {
            return [.pressShortcut(keys: ["cmd", "c"])]
        }
        if lower == "yapıştır" || lower == "paste" {
            return [.pressShortcut(keys: ["cmd", "v"])]
        }
        if lower == "kaydet" || lower == "save" {
            return [.pressShortcut(keys: ["cmd", "s"])]
        }
        if lower == "aşağı kaydır" || lower == "scroll down" {
            return [.scroll(deltaX: 0, deltaY: -8)]
        }
        if lower == "yukarı kaydır" || lower == "scroll up" {
            return [.scroll(deltaX: 0, deltaY: 8)]
        }

        // 2. Detect optional browser target ("Safari'de ...", "Chrome'da ...")
        var browserApp: String? = nil
        if lower.contains("safari") { browserApp = "Safari" }
        else if lower.contains("chrome") { browserApp = "Google Chrome" }
        else if lower.contains("arc") { browserApp = "Arc" }
        else if lower.contains("firefox") { browserApp = "Firefox" }

        // 3. Instant web searches: "YouTube'da <query> ara" / "Google'da <query> ara"
        if lower.hasSuffix(" ara") || lower.hasSuffix(" arat") {
            let cleanPrompt = lower
                .replacingOccurrences(of: " arat", with: "")
                .replacingOccurrences(of: " ara", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanPrompt.contains("youtube") {
                let query = cleanPrompt
                    .replacingOccurrences(of: "youtube'da", with: "")
                    .replacingOccurrences(of: "youtube’da", with: "")
                    .replacingOccurrences(of: "youtubeda", with: "")
                    .replacingOccurrences(of: "youtube", with: "")
                    .replacingOccurrences(of: "safari'de", with: "")
                    .replacingOccurrences(of: "chrome'da", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !query.isEmpty, let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                    return [.openURL(url: "https://www.youtube.com/results?search_query=\(encoded)", app: browserApp)]
                }
            }
            if cleanPrompt.contains("google") {
                let query = cleanPrompt
                    .replacingOccurrences(of: "google'da", with: "")
                    .replacingOccurrences(of: "google’da", with: "")
                    .replacingOccurrences(of: "googleda", with: "")
                    .replacingOccurrences(of: "google", with: "")
                    .replacingOccurrences(of: "safari'de", with: "")
                    .replacingOccurrences(of: "chrome'da", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !query.isEmpty, let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                    return [.openURL(url: "https://www.google.com/search?q=\(encoded)", app: browserApp)]
                }
            }
        }

        // 4. Instant popular site opening ONLY for pure bare site launches ("YouTube aç", "Safari'de GitHub aç")
        // NEVER hijack content/video prompts like "YouTube'dan şu Rick and Morty videosunu aç" into a new blank tab!
        let knownSites: [(keywords: [String], url: String)] = [
            (["youtube"], "https://www.youtube.com"),
            (["github"], "https://github.com"),
            (["gmail"], "https://mail.google.com"),
            (["chatgpt"], "https://chatgpt.com"),
            (["claude"], "https://claude.ai"),
            (["instagram"], "https://www.instagram.com"),
            (["twitter", "x.com"], "https://x.com"),
            (["reddit"], "https://www.reddit.com"),
            (["whatsapp"], "https://web.whatsapp.com"),
            (["google"], "https://www.google.com")
        ]
        let onScreenContentCues = [
            "video", "videoyu", "videosunu", "şu ", "bu ", "şunu", "bunu", "kanal", "son ", "ilk ",
            "izle", "şarkı", "film", "bölüm", "yayın", "link", "bağlantı", "sayfa", "sekme",
            "üstteki", "alttaki", "sağdaki", "soldaki", "oradaki", "ekrandaki", "ara", "bul"
        ]
        let mentionsSpecificContent = onScreenContentCues.contains { lower.contains($0) }
        let wordCount = lower.split(separator: " ").count
        if !mentionsSpecificContent
            && wordCount <= 4
            && (lower.contains("aç") || lower.contains("ac") || lower.contains("open"))
            && !looksLikeMultiStepRequest(prompt) {
            for site in knownSites {
                if site.keywords.contains(where: { lower.contains($0) }) {
                    // Don't spawn a duplicate tab if the user is ALREADY on that exact site!
                    if let currentURL = context.browserURL?.lowercased(),
                       site.keywords.contains(where: { currentURL.contains($0) }) {
                        break
                    }
                    return [.openURL(url: site.url, app: browserApp)]
                }
            }
        }

        // 5. Instant direct click on a visible Accessibility element ("<label> tıkla" / "<label> bas")
        if !context.elements.isEmpty && (lower.hasSuffix(" tıkla") || lower.hasSuffix(" tikla") || lower.hasSuffix(" bas") || lower.hasPrefix("click ")) {
            var target = lower
            for sfx in [" butonuna tıkla", " düğmesine tıkla", " butonuna bas", " tıkla", " tikla", " bas"] {
                if target.hasSuffix(sfx) {
                    target = String(target.dropLast(sfx.count))
                    break
                }
            }
            if target.hasPrefix("click ") { target = String(target.dropFirst(6)) }
            for suffix in ["'a", "'e", "'ya", "'ye", "’a", "’e", "’ya", "’ye"] {
                if target.hasSuffix(suffix) { target = String(target.dropLast(suffix.count)) }
            }
            target = target.trimmingCharacters(in: .whitespacesAndNewlines)
            if target.count >= 2 {
                if let match = context.elements.first(where: { $0.label.lowercased() == target })
                    ?? context.elements.first(where: { $0.label.lowercased().contains(target) }) {
                    return [.clickElement(id: match.id, label: match.label)]
                }
            }
        }

        // 6. Instant single-step app launch ("Notlar uygulamasını aç", "Safari aç", "open Terminal")
        let multiStepMarkers = [" ve ", " and ", " sonra ", " then ", " ara", " tıkla", " click", " yaz", " type"]
        if mentionsSpecificContent || multiStepMarkers.contains(where: { lower.contains($0) }) {
            return nil
        }

        if lower.hasSuffix(" aç") || lower.hasSuffix(" ac") {
            var candidate = String(trimmed.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            for suffix in ["uygulamasını", "uygulamasini", "uygulamasın", "'yi", "'yı", "'yu", "'yü", "’yi", "’yı", "’yu", "’yü", "'i", "'ı", "'u", "'ü"] {
                if candidate.lowercased().hasSuffix(suffix) {
                    candidate = String(candidate.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if !candidate.isEmpty && candidate.count <= 26 && candidate.split(separator: " ").count <= 3 {
                return [.openApp(name: candidate)]
            }
        } else if lower.hasPrefix("open ") {
            let candidate = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty && candidate.count <= 26 && candidate.split(separator: " ").count <= 3 {
                return [.openApp(name: candidate)]
            }
        }
        return nil
    }

    /// Parses Turkish/English timestamp expressions like "16. dakikaya", "8 dakiyaya", "8 dk", "dakika 15'e", "2 dakika 30 saniye", "15:30".
    public static func parseTurkishTimestampSeconds(from lower: String) -> Int? {
        if let range = lower.range(of: #"(\d{1,2}):(\d{2})(?::(\d{2}))?"#, options: .regularExpression) {
            let parts = lower[range].split(separator: ":")
            if parts.count == 3, let h = Int(parts[0]), let m = Int(parts[1]), let s = Int(parts[2]) {
                return h * 3600 + m * 60 + s
            } else if parts.count == 2, let m = Int(parts[0]), let s = Int(parts[1]) {
                return m * 60 + s
            }
        }
        var total = 0
        var matched = false
        if let regex = try? NSRegularExpression(pattern: #"(?:(\d{1,2})\.?\s*(?:saat\w*|hours?|hr)|(?:saat)\s*(\d{1,2}))"#),
           let m = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
            for idx in 1...2 {
                if let r = Range(m.range(at: idx), in: lower), let hrs = Int(lower[r]) {
                    total += hrs * 3600
                    matched = true
                    break
                }
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"(?:(\d{1,3})\.?\s*(?:dak(?:ika|iya|ka)\w*|dk\.?\w*|min(?:ute)?s?)|(?:dak(?:ika|iya|ka)\w*|minute)\s*(\d{1,3}))"#),
           let m = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
            for idx in 1...2 {
                if let r = Range(m.range(at: idx), in: lower), let mins = Int(lower[r]) {
                    total += mins * 60
                    matched = true
                    break
                }
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"(?:(\d{1,3})\.?\s*(?:saniye\w*|sn\.?|sec(?:ond)?s?)|(?:saniye|second)\s*(\d{1,3}))"#),
           let m = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
            for idx in 1...2 {
                if let r = Range(m.range(at: idx), in: lower), let secs = Int(lower[r]) {
                    total += secs
                    matched = true
                    break
                }
            }
        }
        return matched ? total : nil
    }

    public func log(_ category: String, _ message: String) {
        logs.insert(AgentLogEntry(category: category, message: message), at: 0)
        if logs.count > 120 {
            logs.removeLast(logs.count - 120)
        }
    }
}
