import Foundation
import AppKit
import SwiftUI
import Observation
import HercaiCore

public struct ClickRippleEffect: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let point: CGPoint
    public let createdAt: Date

    public init(id: UUID = UUID(), point: CGPoint, createdAt: Date = Date()) {
        self.id = id
        self.point = point
        self.createdAt = createdAt
    }
}

public struct CursorTrailDot: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let point: CGPoint

    public init(id: UUID = UUID(), point: CGPoint) {
        self.id = id
        self.point = point
    }
}

/// Floating chat/action box anchored right next to Hercai's independent AI cursor.
public enum CursorBubbleContent: Equatable, Sendable {
    case shortcut(keys: [String])
    case typing(text: String)
    case reply(text: String)
    case status(icon: String, text: String)
}

/// Short-lived visual confirmation flash rendered directly on the AI cursor (e.g. green check or crimson shake).
public enum CursorTransientFeedback: Equatable, Sendable {
    case success
    case error
}

@MainActor
@Observable
public final class OverlayState {
    public var isVisible: Bool = false
    public var agentState: AgentState = .idle
    public var cursorPoint: CGPoint?
    public var cursorLabel: String = "Hercai"
    public var cursorTiltDegrees: Double = 0
    public var cursorTrail: [CursorTrailDot] = []
    public var cursorBubble: CursorBubbleContent?
    public var pendingApprovalAction: AgentAction? = nil
    public var isCursorClicking: Bool = false
    public var cursorFeedback: CursorTransientFeedback? = nil
    public var cursorErrorShakeCount: Int = 0
    public var clickRipples: [ClickRippleEffect] = []
    public var highlightRect: CGRect?
    public var highlightLabel: String?
    public var annotations: [ScreenAnnotation] = []
    public var liveTranscript: String = ""
    public var audioLevel: Float = 0.0
    public var speechLipSync: SpeechLipSyncState = .silent
    public var isVoiceListening: Bool = false
    /// When true ("Sadece 'Hercai' ile Tetikle"), Dynamic Island stays collapsed in standby until wake word is heard.
    public var requireWakeWord: Bool = true
    /// Becomes true the instant "Hercai" is detected (or during Push-to-Talk), expanding the Dynamic Island downward.
    public var isWakeWordEngaged: Bool = false
    public var isAskBarOpen: Bool = false
    public var isShowingMicMutedNotice: Bool = false
    public var askInput: String = ""
    public var isPrivacyMasked: Bool = false
    public var wordmarkImage: NSImage? = nil
    public var markImage: NSImage? = nil
    public var presentationMode: HercaiPresentationMode = .trayMenu
    public var languageCode: String = "en-US"
    /// Driven smoothly by `OverlayWindowController` so the black island emerges from & retracts into the physical notch.
    public var isNotchPresented: Bool = false
    /// True when the pointer (or Hercai's click target) is hovering over the lower expanded Dynamic Island body
    /// so the box smoothly ghosts to translucent click-through, revealing browser address bars underneath.
    public var isGhostingForClickThrough: Bool = false
    /// Top inset below the MacBook notch / menu bar for the Dynamic Island HUD.
    public var notchTopPadding: CGFloat = 38
    /// Distance in points from the bottom of the screen (kept for spawn calculations).
    public var dockBottomPadding: CGFloat = 86
    /// Horizontal center offset relative to full screen width.
    public var dockCenterXOffset: CGFloat = 0

    // Floating Animated Desktop Mascot Companion state (appears in open screen space away from cursor!)
    public var isMascotEnabled: Bool = true
    public var isMascotPresented: Bool = false
    public var mascotMood: HercaiMascotMood = .idle
    public var mascotSpeechText: String? = nil
    public var mascotGazeVector: CGPoint = .zero
    public var mascotIsOnRightEdge: Bool = true
    public var mascotBurstNonce: Int = 0

    /// True when the Dynamic Island should expand below the notch (listening, busy, Ask Bar, mic-muted notice, or tray-mode HUD).
    public var isNotchExpanded: Bool {
        guard isNotchPresented else { return false }
        if isAskBarOpen || isShowingMicMutedNotice || agentState.isBusy || isPrivacyMasked {
            return true
        }
        if isVoiceListening {
            if requireWakeWord {
                return isWakeWordEngaged
            }
            return true
        }
        return presentationMode == .trayMenu && isVisible
    }

    public init() {}
}

/// Transparent, click-through multi-monitor macOS overlay hosting one `NSPanel` per connected display
/// so Hercai's Freefall AI cursor, motion trail, highlights, and speech bubble glide seamlessly across
/// MacBook + external monitors even when "Displays have separate Spaces" is enabled.
@MainActor
public final class OverlayWindowController {
    public let state = OverlayState()
    public var onToggleMicrophone: (() -> Void)?
    public var onStopPressed: (() -> Void)?
    public var onSubmitAsk: ((String) -> Void)?
    public var onGearButtonClicked: ((NSView) -> Void)?
    public var onApprovalDecision: ((Bool) -> Void)?
    public private(set) weak var gearAnchorView: NSView?

    private var panels: [NSPanel] = []
    private var notchPanel: NSPanel?
    private var approvalPanel: NSPanel?
    private var mascotPanel: NSPanel?
    private var physicalNotchWidth: CGFloat = 0
    private var physicalNotchHeight: CGFloat = 0
    private var screenObserver: NSObjectProtocol?
    private var activeGlideTask: Task<Void, Never>?
    private var bubbleDismissTask: Task<Void, Never>?
    private var feedbackDismissTask: Task<Void, Never>?
    private var notchRetractTask: Task<Void, Never>?
    private var micMutedDismissTask: Task<Void, Never>?
    private var mascotDismissTask: Task<Void, Never>?
    private var mascotOrderOutTask: Task<Void, Never>?
    private var mascotCelebrationTask: Task<Void, Never>?
    private var lastMascotDodgeTime: Date = .distantPast
    private static let mascotPanelSize = CGSize(width: 260, height: 146)
    private var notchGlobalMouseMonitor: Any?
    private var notchLocalMouseMonitor: Any?
    private var isAutomationClickThrough: Bool = false
    private var glideFlipSign: CGFloat = 1.0

    public init() {
        updateDockMetrics()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rebuildPanelsIfVisible()
            }
        }
    }

    public func updateDockMetrics() {
        guard let screen = NSScreen.screens.first else { return }
        let full = screen.frame
        let visible = screen.visibleFrame
        let bottomDockHeight = max(0, visible.minY - full.minY)
        let topMenuBarHeight = max(24, full.maxY - visible.maxY)
        let notchHeight = screen.safeAreaInsets.top
        state.notchTopPadding = max(notchHeight, topMenuBarHeight) + 8
        state.dockBottomPadding = bottomDockHeight > 8 ? (bottomDockHeight + 14) : 20
        state.dockCenterXOffset = visible.midX - full.midX
    }

    private func rebuildPanelsIfVisible() {
        let wasVisible = state.isVisible
        destroyPanels()
        updateDockMetrics()
        if wasVisible || state.presentationMode == .dynamicIsland {
            createPanelsForAllScreens()
            if wasVisible {
                for panel in panels {
                    panel.orderFrontRegardless()
                }
            }
            updateNotchPanelFrame()
            notchPanel?.orderFrontRegardless()
        }
    }

    public func syncPresentationMode(_ mode: HercaiPresentationMode) {
        notchRetractTask?.cancel()
        notchRetractTask = nil
        state.presentationMode = mode
        if mode == .dynamicIsland {
            if panels.count != NSScreen.screens.count || panels.isEmpty || notchPanel == nil {
                destroyPanels()
                createPanelsForAllScreens()
            }
            updateDockMetrics()
            let wasPresented = state.isNotchPresented
            updateNotchPanelFrame(forceExpandedBounds: false)
            notchPanel?.orderFrontRegardless()
            if !wasPresented {
                // Smoothly grow left/right wings out of the physical MacBook notch
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                        self.state.isNotchPresented = true
                    }
                }
            }
        } else {
            if !state.isVisible {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                    state.isNotchPresented = false
                }
                notchRetractTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(320))
                    guard !Task.isCancelled, let self, !self.state.isVisible, self.state.presentationMode == .trayMenu else { return }
                    self.notchPanel?.orderOut(nil)
                }
            } else {
                updateNotchPanelFrame(forceExpandedBounds: true)
            }
        }
    }

    public func updateNotchPanelFrame(forceExpandedBounds: Bool? = nil) {
        guard let primary = NSScreen.screens.first, let nPanel = notchPanel else { return }
        let expanded = forceExpandedBounds ?? state.isNotchExpanded
        let hasNotch = physicalNotchWidth > 80 && physicalNotchHeight > 16
        let topClearance: CGFloat = hasNotch ? physicalNotchHeight : 28
        let idleWidth: CGFloat = hasNotch ? (physicalNotchWidth + 92) : 136
        let targetWidth: CGFloat = expanded ? 410 : (idleWidth + 12)
        let targetHeight: CGFloat = expanded ? (state.isAskBarOpen ? 156 : 118) : max(30, topClearance + 2)
        let targetFrame = NSRect(
            x: primary.frame.midX - targetWidth / 2.0,
            y: primary.frame.maxY - targetHeight,
            width: targetWidth,
            height: targetHeight
        )
        if abs(nPanel.frame.width - targetFrame.width) > 0.5 ||
           abs(nPanel.frame.height - targetFrame.height) > 0.5 ||
           abs(nPanel.frame.minX - targetFrame.minX) > 0.5 ||
           abs(nPanel.frame.minY - targetFrame.minY) > 0.5 {
            nPanel.setFrame(targetFrame, display: true)
        }
        refreshNotchMouseInteractivity()
    }

    /// Pure hit-testing rule that prevents the expanded Dynamic Island from ever blocking clicks
    /// on browser address bars, search inputs, or tabs directly underneath the notch.
    /// Only the top notch/menu-bar button strip (H logo, Mic, Gear, ESC) or an open Ask Bar accepts clicks;
    /// the entire lower expanded waveform/transcript box is strictly click-through!
    public static func shouldNotchIgnoreMouseEvents(
        mousePoint: CGPoint,
        notchFrame: CGRect,
        interactiveTopHeight: CGFloat,
        isAskBarOpen: Bool,
        isAutomationClickThrough: Bool
    ) -> Bool {
        if isAutomationClickThrough {
            return true
        }
        if isAskBarOpen {
            return false
        }
        let stripH = max(28, min(interactiveTopHeight, notchFrame.height))
        let topInteractiveStrip = CGRect(
            x: notchFrame.minX,
            y: notchFrame.maxY - stripH,
            width: notchFrame.width,
            height: stripH
        )
        return !topInteractiveStrip.contains(mousePoint)
    }

    /// Called by `ActionExecutor` right before posting synthetic `CGEvent` mouse clicks/drags
    /// so Hercai's clicks pass 100% cleanly through the Dynamic Island into the browser or app underneath.
    public func setAutomationClickThrough(_ active: Bool, targetPoint: CGPoint? = nil) {
        isAutomationClickThrough = active
        if active {
            notchPanel?.ignoresMouseEvents = true
            let nearTopIsland: Bool = {
                guard let targetPoint, let primary = NSScreen.screens.first else { return false }
                let primaryCG = cgBounds(for: primary)
                let notchCG = CGRect(
                    x: primaryCG.midX - 220,
                    y: primaryCG.minY,
                    width: 440,
                    height: 170
                )
                return notchCG.contains(targetPoint)
            }()
            if nearTopIsland && !state.isGhostingForClickThrough {
                withAnimation(.easeOut(duration: 0.12)) {
                    state.isGhostingForClickThrough = true
                }
            }
        } else {
            refreshNotchMouseInteractivity()
        }
    }

    /// Synchronizes `notchPanel.ignoresMouseEvents` and subtle ghost transparency with the live pointer position.
    public func refreshNotchMouseInteractivity(mousePoint: CGPoint? = nil) {
        guard let nPanel = notchPanel else { return }
        let pt = mousePoint ?? NSEvent.mouseLocation
        let topClearance: CGFloat = (physicalNotchWidth > 80 && physicalNotchHeight > 16) ? physicalNotchHeight : 28
        let interactiveStripHeight = topClearance + 6

        let shouldIgnore = Self.shouldNotchIgnoreMouseEvents(
            mousePoint: pt,
            notchFrame: nPanel.frame,
            interactiveTopHeight: interactiveStripHeight,
            isAskBarOpen: state.isAskBarOpen,
            isAutomationClickThrough: isAutomationClickThrough
        )
        if nPanel.ignoresMouseEvents != shouldIgnore {
            nPanel.ignoresMouseEvents = shouldIgnore
        }

        // Gently ghost the lower expanded body when the user hovers directly over it (e.g. clicking Chrome's URL bar underneath)
        let shouldGhost: Bool
        if isAutomationClickThrough {
            shouldGhost = state.isGhostingForClickThrough
        } else if state.isNotchExpanded && !state.isAskBarOpen && nPanel.isVisible {
            let lowerBodyRect = CGRect(
                x: nPanel.frame.minX,
                y: nPanel.frame.minY,
                width: nPanel.frame.width,
                height: max(0, nPanel.frame.height - interactiveStripHeight)
            )
            shouldGhost = lowerBodyRect.contains(pt)
        } else {
            shouldGhost = false
        }
        if state.isGhostingForClickThrough != shouldGhost {
            withAnimation(.easeOut(duration: 0.14)) {
                state.isGhostingForClickThrough = shouldGhost
            }
        }
    }

    private func startNotchHitTestMonitors() {
        stopNotchHitTestMonitors()
        notchGlobalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNotchMouseInteractivity()
            }
        }
        notchLocalMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.refreshNotchMouseInteractivity()
            return event
        }
    }

    private func stopNotchHitTestMonitors() {
        if let gm = notchGlobalMouseMonitor {
            NSEvent.removeMonitor(gm)
            notchGlobalMouseMonitor = nil
        }
        if let lm = notchLocalMouseMonitor {
            NSEvent.removeMonitor(lm)
            notchLocalMouseMonitor = nil
        }
    }

    private func cgBounds(for screen: NSScreen) -> CGRect {
        if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return CGDisplayBounds(CGDirectDisplayID(num.uint32Value))
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        return CGRect(
            x: screen.frame.minX,
            y: primaryHeight - screen.frame.maxY,
            width: screen.frame.width,
            height: screen.frame.height
        )
    }

    private func destroyPanels() {
        stopNotchHitTestMonitors()
        notchRetractTask?.cancel()
        notchRetractTask = nil
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
        notchPanel?.orderOut(nil)
        notchPanel = nil
        approvalPanel?.orderOut(nil)
        approvalPanel = nil
        mascotDismissTask?.cancel()
        mascotDismissTask = nil
        mascotOrderOutTask?.cancel()
        mascotOrderOutTask = nil
        mascotCelebrationTask?.cancel()
        mascotCelebrationTask = nil
        state.isMascotPresented = false
        mascotPanel?.orderOut(nil)
        mascotPanel = nil
    }

    public func show(spawnCursorIfNeeded: Bool = true) {
        notchRetractTask?.cancel()
        notchRetractTask = nil
        micMutedDismissTask?.cancel()
        micMutedDismissTask = nil
        state.isShowingMicMutedNotice = false

        if panels.count != NSScreen.screens.count || panels.isEmpty || notchPanel == nil {
            destroyPanels()
            createPanelsForAllScreens()
        }
        updateDockMetrics()
        if let primary = NSScreen.screens.first {
            if spawnCursorIfNeeded && state.cursorPoint == nil {
                // Spawn smoothly just below the top Dynamic Island on primary display
                state.cursorPoint = CGPoint(
                    x: primary.frame.width * 0.5,
                    y: state.notchTopPadding + 78
                )
            }
        }
        for panel in panels {
            panel.orderFrontRegardless()
        }

        // Expand transparent panel bounds BEFORE SwiftUI springs open so nothing clips while emerging from notch
        updateNotchPanelFrame(forceExpandedBounds: true)
        let alreadyPresented = state.isNotchPresented && state.isVisible
        notchPanel?.orderFrontRegardless()

        if alreadyPresented {
            state.isVisible = true
            state.isNotchPresented = true
            syncNotchExpansionFrame()
        } else {
            // Animate smoothly OUT OF the physical MacBook notch on the very next frame!
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                    self.state.isVisible = true
                    self.state.isNotchPresented = true
                }
                self.syncNotchExpansionFrame()
            }
        }
    }

    /// Smoothly expands or retracts the Dynamic Island panel frame whenever wake-word / listening / busy state changes.
    public func syncNotchExpansionFrame() {
        notchRetractTask?.cancel()
        notchRetractTask = nil

        if state.isNotchExpanded {
            if panels.count != NSScreen.screens.count || panels.isEmpty || notchPanel == nil {
                destroyPanels()
                createPanelsForAllScreens()
            }
            updateNotchPanelFrame(forceExpandedBounds: true)
            notchPanel?.orderFrontRegardless()
            withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                state.isNotchPresented = true
            }
        } else {
            let keepWings = (state.presentationMode == .dynamicIsland)
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                state.isNotchPresented = keepWings
                if !keepWings && !state.isVoiceListening && !state.agentState.isBusy && !state.isAskBarOpen {
                    state.isVisible = false
                }
            }
            notchRetractTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(340))
                guard !Task.isCancelled, let self, !self.state.isNotchExpanded else { return }
                if self.state.presentationMode == .dynamicIsland {
                    self.updateNotchPanelFrame(forceExpandedBounds: false)
                    self.notchPanel?.orderFrontRegardless()
                } else {
                    self.notchPanel?.orderOut(nil)
                }
            }
        }
    }

    public func toggleAskBar() {
        if state.isVisible && state.isAskBarOpen {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                state.isAskBarOpen = false
            }
            updateNotchPanelFrame()
            if !state.isVoiceListening && !state.agentState.isBusy {
                hide()
            }
        } else {
            state.isAskBarOpen = true
            show(spawnCursorIfNeeded: false)
            refreshNotchMouseInteractivity()
            DispatchQueue.main.async { [weak self] in
                guard let self, let nPanel = self.notchPanel else { return }
                nPanel.ignoresMouseEvents = false
                NSApp.activate(ignoringOtherApps: true)
                nPanel.orderFrontRegardless()
                nPanel.makeKeyAndOrderFront(nil)
            }
        }
    }

    public func hide() {
        activeGlideTask?.cancel()
        activeGlideTask = nil
        bubbleDismissTask?.cancel()
        bubbleDismissTask = nil
        feedbackDismissTask?.cancel()
        feedbackDismissTask = nil
        notchRetractTask?.cancel()
        notchRetractTask = nil
        micMutedDismissTask?.cancel()
        micMutedDismissTask = nil

        state.askInput = ""
        state.isShowingMicMutedNotice = false
        state.cursorPoint = nil
        state.cursorTiltDegrees = 0
        state.cursorTrail.removeAll()
        state.cursorBubble = nil
        state.pendingApprovalAction = nil
        state.cursorFeedback = nil
        approvalPanel?.orderOut(nil)
        dismissMascot(celebrateFirst: false)
        state.highlightRect = nil
        state.highlightLabel = nil
        state.annotations.removeAll()
        state.clickRipples.removeAll()
        for panel in panels {
            panel.orderOut(nil)
        }

        // Liquidly retract the Dynamic Island BACK UP into the physical MacBook notch!
        let keepWings = (state.presentationMode == .dynamicIsland)
        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
            state.isVisible = false
            state.isAskBarOpen = false
            state.isNotchPresented = keepWings
        }

        // Wait for the liquid retraction animation to complete before shrinking/hiding the NSPanel
        notchRetractTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled, let self, !self.state.isNotchExpanded else { return }
            if self.state.presentationMode == .dynamicIsland {
                self.updateNotchPanelFrame(forceExpandedBounds: false)
                self.notchPanel?.orderFrontRegardless()
            } else {
                self.notchPanel?.orderOut(nil)
            }
        }
    }

    /// Displays `Mikrofon Kapalı` inside the Dynamic Island for `duration` seconds (default 2.5s),
    /// then smoothly retracts the bottom body back up to the physical MacBook notch height.
    public func showMicMutedBrieflyAndCollapse(duration: Double = 2.5) {
        notchRetractTask?.cancel()
        notchRetractTask = nil
        micMutedDismissTask?.cancel()
        micMutedDismissTask = nil

        state.isVoiceListening = false
        state.audioLevel = 0
        state.speechLipSync = .silent
        state.liveTranscript = ""
        state.isShowingMicMutedNotice = true

        if panels.count != NSScreen.screens.count || panels.isEmpty || notchPanel == nil {
            destroyPanels()
            createPanelsForAllScreens()
        }
        updateNotchPanelFrame(forceExpandedBounds: true)
        notchPanel?.orderFrontRegardless()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            state.isVisible = true
            state.isNotchPresented = true
        }

        micMutedDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((duration * 1000).rounded())))
            guard !Task.isCancelled, let self else { return }
            guard !self.state.isVoiceListening, !self.state.agentState.isBusy, !self.state.isAskBarOpen else {
                self.state.isShowingMicMutedNotice = false
                return
            }
            self.hide()
        }
    }

    public func showHighlight(axRect: CGRect, label: String) {
        show()
        state.highlightRect = axRect
        state.highlightLabel = label
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            if self?.state.highlightRect == axRect {
                self?.state.highlightRect = nil
                self?.state.highlightLabel = nil
            }
        }
    }

    /// Skydive-style On-Screen Guidance callout: draws a glowing target frame, pointer arrow,
    /// and AMOLED note card without clicking the element, auto-dismissing after `duration`.
    public func showAnnotation(rect: CGRect, note: String, stepNumber: Int? = nil, duration: Double = 7.5) {
        show(spawnCursorIfNeeded: false)
        let paddedRect = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: max(28, rect.width),
            height: max(22, rect.height)
        )
        let annotation = ScreenAnnotation(
            targetRect: paddedRect,
            note: note,
            stepNumber: stepNumber,
            duration: duration
        )
        withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.24)) {
            state.annotations.append(annotation)
            if state.annotations.count > 4 {
                state.annotations.removeFirst(state.annotations.count - 4)
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.state.annotations.removeAll { $0.id == annotation.id }
            }
            if self.state.annotations.isEmpty && !self.state.isVoiceListening && !self.state.agentState.isBusy && !self.state.isAskBarOpen {
                self.hide()
            }
        }
    }

    public func clearAnnotations() {
        withAnimation(.easeOut(duration: 0.16)) {
            state.annotations.removeAll()
        }
    }

    /// Fire-and-forget realistic curved cursor glide.
    public func moveAICursor(to axPoint: CGPoint, label: String? = nil) {
        activeGlideTask?.cancel()
        activeGlideTask = Task { @MainActor [weak self] in
            await self?.glideAICursor(to: axPoint, label: label)
        }
    }

    /// Instant 0ms cursor position sync used while actively drawing or dragging so the AI cursor
    /// tracks the physical pen tip pixel-for-pixel without restarting Bezier glide animations.
    public func snapAICursor(to axPoint: CGPoint, label: String? = nil) {
        activeGlideTask?.cancel()
        activeGlideTask = nil
        let localizedLabel = label.map { HercaiL10n.t($0, lang: state.languageCode) }
        if let localizedLabel, !localizedLabel.isEmpty {
            state.cursorLabel = localizedLabel
        }
        state.cursorPoint = axPoint
        state.cursorTiltDegrees = 0
        if state.isMascotEnabled {
            if !state.isMascotPresented {
                showMascot(mood: .acting, speech: localizedLabel)
            }
            updateMascotTracking(forCursorCGPoint: axPoint)
        }
    }

    /// Ultra-realistic 60 fps curved quadratic Bezier cursor glide with human-like quintic ease-in-out,
    /// subtle velocity tilt, and fading motion trail. Awaits arrival at the target point.
    public func glideAICursor(to target: CGPoint, label: String? = nil) async {
        show(spawnCursorIfNeeded: true)
        let localizedLabel = label.map { HercaiL10n.t($0, lang: state.languageCode) }
        if let localizedLabel, !localizedLabel.isEmpty {
            state.cursorLabel = localizedLabel
        }
        if state.isMascotEnabled {
            if !state.isMascotPresented {
                showMascot(mood: .acting, speech: localizedLabel)
            }
            updateMascotTracking(forCursorCGPoint: target)
        }

        let start = state.cursorPoint ?? target
        let dx = target.x - start.x
        let dy = target.y - start.y
        let distance = hypot(dx, dy)

        if distance < 4 {
            state.cursorPoint = target
            state.cursorTiltDegrees = 0
            return
        }

        // Fitts's-law inspired natural duration (240 ms for short hops up to 580 ms across screen)
        let durationSec = min(0.58, max(0.24, 0.22 + Double(distance) / 2100.0))
        let fps: Double = 60.0
        let totalSteps = max(14, Int((durationSec * fps).rounded()))
        let frameDelayNs = UInt64((durationSec / Double(totalSteps)) * 1_000_000_000)

        // Organic perpendicular arc offset so the cursor moves in a natural human curve, not a robotic straight line
        glideFlipSign = -glideFlipSign
        let ux = -dy / distance
        let uy = dx / distance
        let arcHeight = min(58.0, distance * 0.14) * glideFlipSign
        let control = CGPoint(
            x: (start.x + target.x) * 0.5 + ux * arcHeight,
            y: (start.y + target.y) * 0.5 + uy * arcHeight
        )

        var prevPoint = start
        state.cursorTrail.removeAll(keepingCapacity: true)

        for step in 1...totalSteps {
            if Task.isCancelled {
                state.cursorTiltDegrees = 0
                state.cursorTrail.removeAll()
                return
            }

            let linearT = Double(step) / Double(totalSteps)
            // Quintic ease-in-out: silky acceleration from rest, brisk middle glide, soft landing
            let t: Double = linearT < 0.5
                ? 16.0 * pow(linearT, 5.0)
                : 1.0 - pow(-2.0 * linearT + 2.0, 5.0) / 2.0

            let inv = 1.0 - t
            let px = inv * inv * start.x + 2.0 * inv * t * control.x + t * t * target.x
            let py = inv * inv * start.y + 2.0 * inv * t * control.y + t * t * target.y
            let nextPoint = CGPoint(x: px, y: py)

            let vx = nextPoint.x - prevPoint.x
            let tilt = max(-11.0, min(11.0, Double(vx) * 0.45))

            state.cursorPoint = nextPoint
            state.cursorTiltDegrees = tilt

            if step % 2 == 0 {
                state.cursorTrail.append(CursorTrailDot(point: nextPoint))
                if state.cursorTrail.count > 7 {
                    state.cursorTrail.removeFirst(state.cursorTrail.count - 7)
                }
            }

            prevPoint = nextPoint
            try? await Task.sleep(nanoseconds: frameDelayNs)
        }

        state.cursorPoint = target
        state.cursorTiltDegrees = 0
        if state.isMascotEnabled && state.isMascotPresented {
            updateMascotTracking(forCursorCGPoint: target)
        }

        // Softly evaporate trail after arrival
        Task { @MainActor [weak self] in
            for _ in 0..<7 {
                try? await Task.sleep(for: .milliseconds(26))
                guard let self, !self.state.cursorTrail.isEmpty else { break }
                self.state.cursorTrail.removeFirst()
            }
        }
    }

    public func triggerAIClickRipple(at axPoint: CGPoint) {
        show(spawnCursorIfNeeded: false)
        state.cursorPoint = axPoint
        state.cursorTiltDegrees = 0
        state.isCursorClicking = true
        let ripple = ClickRippleEffect(point: axPoint)
        state.clickRipples.append(ripple)

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(190))
            self?.state.isCursorClicking = false
            try? await Task.sleep(for: .milliseconds(560))
            self?.state.clickRipples.removeAll { $0.id == ripple.id }
        }
    }

    /// Briefly illuminates the AI cursor emerald green with a bottom-right checkmark badge.
    public func flashCursorSuccess(duration: Double = 1.6) {
        feedbackDismissTask?.cancel()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
            state.cursorFeedback = .success
        }
        if state.isMascotEnabled && state.isMascotPresented {
            state.mascotMood = .happy
            state.mascotBurstNonce += 1
        }
        feedbackDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((duration * 1000).rounded())))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if self?.state.cursorFeedback == .success {
                    self?.state.cursorFeedback = nil
                }
            }
        }
    }

    /// Flashes the AI cursor crimson with an error badge and triggers a crisp horizontal shake animation.
    public func flashCursorError(duration: Double = 2.6) {
        feedbackDismissTask?.cancel()
        withAnimation(.spring(response: 0.22, dampingFraction: 0.65)) {
            state.cursorFeedback = .error
            state.cursorErrorShakeCount += 1
        }
        feedbackDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((duration * 1000).rounded())))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if self?.state.cursorFeedback == .error {
                    self?.state.cursorFeedback = nil
                }
            }
        }
    }

    /// Shows a crisp macOS keycap shortcut box right next to the AI cursor (e.g. ⌘ + T).
    public func showCursorShortcut(_ keys: [String]) {
        show(spawnCursorIfNeeded: true)
        setCursorBubble(.shortcut(keys: keys), autoDismissAfter: 2.8)
    }

    /// Shows live typed text right next to the AI cursor.
    public func showCursorTyping(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        show(spawnCursorIfNeeded: true)
        setCursorBubble(.typing(text: String(trimmed.prefix(80))), autoDismissAfter: 3.2)
    }

    /// Shows Hercai's spoken / chat reply inside a sleek floating bubble beside the AI cursor.
    public func showCursorReply(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        show(spawnCursorIfNeeded: true)
        let preview = String(trimmed.prefix(180))
        setCursorBubble(.reply(text: preview), autoDismissAfter: 4.8)
        if state.isMascotEnabled {
            showMascot(mood: .talking, speech: String(trimmed.prefix(96)), autoHideAfter: 4.8)
        }
    }

    /// Shows compact action feedback right next to the AI cursor.
    public func showCursorStatus(icon: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        show(spawnCursorIfNeeded: true)
        setCursorBubble(.status(icon: icon, text: String(trimmed.prefix(90))), autoDismissAfter: 3.0)
    }

    /// Computes the exact AppKit window frame for the clickable approval card right next to the AI cursor,
    /// flipping left/up cleanly near display edges and working identically across MacBook + external monitors.
    public static func approvalPanelFrame(
        near cursorCGPoint: CGPoint,
        cardSize: CGSize,
        screenCGFrame: CGRect,
        screenAppKitFrame: CGRect
    ) -> NSRect {
        let localX = cursorCGPoint.x - screenCGFrame.minX
        let localY = cursorCGPoint.y - screenCGFrame.minY
        let pad: CGFloat = 14

        // Prefer placing right + slightly below the cursor pill (matching CursorFloatingBubbleView)
        let flipLeft = (localX + 26 + cardSize.width + pad) > screenCGFrame.width
        let flipUp = (localY + 46 + cardSize.height + pad) > screenCGFrame.height

        let cgX: CGFloat = flipLeft
            ? max(pad, localX - cardSize.width - 18)
            : min(screenCGFrame.width - cardSize.width - pad, max(pad, localX + 24))
        let cgY: CGFloat = flipUp
            ? max(pad + 36, localY - cardSize.height - 14)
            : min(screenCGFrame.height - cardSize.height - pad, max(pad + 36, localY + 44))

        // Convert local CG top-left (cgX, cgY) into global AppKit bottom-left origin
        let appKitX = screenAppKitFrame.minX + cgX
        let appKitY = screenAppKitFrame.maxY - cgY - cardSize.height
        return NSRect(x: appKitX.rounded(), y: appKitY.rounded(), width: cardSize.width, height: cardSize.height)
    }

    /// Shows an interactive, clickable "Onaylıyor musun?" approval bubble right beside the AI cursor
    /// with Onayla / Reddet buttons, without blocking clicks anywhere else on the screen.
    public func showCursorApproval(for action: AgentAction, at targetCGPoint: CGPoint? = nil) {
        show(spawnCursorIfNeeded: true)
        bubbleDismissTask?.cancel()
        bubbleDismissTask = nil
        state.cursorBubble = nil
        state.pendingApprovalAction = action
        state.cursorLabel = HercaiL10n.t("Onay Bekliyor", lang: state.languageCode)

        if let pt = targetCGPoint {
            state.cursorPoint = pt
        }
        let anchorCG: CGPoint = state.cursorPoint ?? {
            if let primary = NSScreen.screens.first {
                let cg = cgBounds(for: primary)
                return CGPoint(x: cg.midX, y: cg.midY)
            }
            return CGPoint(x: 640, y: 420)
        }()

        let screens = NSScreen.screens
        let matchedScreen: NSScreen? = screens.first { screen in
            cgBounds(for: screen).contains(anchorCG)
        } ?? screens.first

        guard let screen = matchedScreen else { return }
        let screenCG = cgBounds(for: screen)
        let cardSize = CGSize(width: 284, height: 126)
        let frame = Self.approvalPanelFrame(
            near: anchorCG,
            cardSize: cardSize,
            screenCGFrame: screenCG,
            screenAppKitFrame: screen.frame
        )

        let rootView = CursorApprovalBubbleView(
            action: action,
            languageCode: state.languageCode,
            onApprove: { [weak self] in
                self?.dismissCursorApproval()
                self?.onApprovalDecision?(true)
            },
            onReject: { [weak self] in
                self?.dismissCursorApproval()
                self?.onApprovalDecision?(false)
            }
        )

        if let existing = approvalPanel {
            existing.contentView = NSHostingView(rootView: rootView)
            existing.setFrame(frame, display: true)
            existing.orderFrontRegardless()
        } else {
            let panel = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = false
            panel.acceptsMouseMovedEvents = true
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.contentView = NSHostingView(rootView: rootView)
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            self.approvalPanel = panel
        }
    }

    /// Dismisses the clickable floating approval bubble next to the AI cursor.
    public func dismissCursorApproval() {
        state.pendingApprovalAction = nil
        approvalPanel?.orderOut(nil)
    }

    // MARK: - Animated Floating Desktop Mascot Companion (Open-Space Smart Placement)

    /// Selects the cleanest open corner inside `visibleFrame` (AppKit bottom-left coordinates)
    /// farthest away from the mouse / AI cursor points, with hysteresis so the mascot stays calm
    /// unless a pointer enters within `dodgeThreshold` of its current spot.
    public static func bestOpenMascotFrame(
        visibleFrame: CGRect,
        panelSize: CGSize = CGSize(width: 280, height: 158),
        avoidAppKitPoints: [CGPoint],
        currentOrigin: CGPoint? = nil,
        dodgeThreshold: CGFloat = 215
    ) -> (frame: NSRect, isOnRightEdge: Bool) {
        let sidePad: CGFloat = 24
        let bottomPad: CGFloat = 20
        let topPad: CGFloat = 18

        let rightX = max(visibleFrame.minX + sidePad, visibleFrame.maxX - panelSize.width - sidePad)
        let leftX = visibleFrame.minX + sidePad
        let bottomY = visibleFrame.minY + bottomPad
        let topY = max(bottomY, visibleFrame.maxY - panelSize.height - topPad)

        // Hysteresis: if mascot already sits comfortably in a slot and no cursor is close, keep it steady.
        if let cur = currentOrigin {
            let clampedCur = CGPoint(
                x: min(max(cur.x, leftX), rightX),
                y: min(max(cur.y, bottomY), topY)
            )
            let mascotCenter = CGPoint(
                x: clampedCur.x + panelSize.width * 0.5,
                y: clampedCur.y + panelSize.height * 0.45
            )
            let nearest = avoidAppKitPoints
                .map { hypot($0.x - mascotCenter.x, $0.y - mascotCenter.y) }
                .min() ?? .greatestFiniteMagnitude
            if nearest >= dodgeThreshold {
                let onRight = (clampedCur.x + panelSize.width * 0.5) >= visibleFrame.midX
                return (
                    NSRect(origin: CGPoint(x: clampedCur.x.rounded(), y: clampedCur.y.rounded()), size: panelSize),
                    onRight
                )
            }
        }

        // 4 clean resting zones with gentle preference toward cozy bottom-right above Dock.
        let candidates: [(origin: CGPoint, isRight: Bool, bonus: CGFloat)] = [
            (CGPoint(x: rightX, y: bottomY), true, 46),
            (CGPoint(x: leftX, y: bottomY), false, 24),
            (CGPoint(x: rightX, y: topY), true, 12),
            (CGPoint(x: leftX, y: topY), false, 0)
        ]

        var best = candidates[0]
        var bestScore: CGFloat = -.greatestFiniteMagnitude

        for slot in candidates {
            let center = CGPoint(
                x: slot.origin.x + panelSize.width * 0.5,
                y: slot.origin.y + panelSize.height * 0.45
            )
            let minDist = avoidAppKitPoints
                .map { hypot($0.x - center.x, $0.y - center.y) }
                .min() ?? 900
            let score = minDist + slot.bonus
            if score > bestScore {
                bestScore = score
                best = slot
            }
        }

        return (
            NSRect(origin: CGPoint(x: best.origin.x.rounded(), y: best.origin.y.rounded()), size: panelSize),
            best.isRight
        )
    }

    private func appKitPoint(fromCGPoint cgPoint: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        return CGPoint(x: cgPoint.x, y: primaryHeight - cgPoint.y)
    }

    private func activeMascotScreen() -> NSScreen? {
        if let aiCG = state.cursorPoint {
            if let matched = NSScreen.screens.first(where: { cgBounds(for: $0).contains(aiCG) }) {
                return matched
            }
        }
        let mouse = NSEvent.mouseLocation
        if let matched = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return matched
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func avoidAppKitPointsForMascot() -> [CGPoint] {
        var pts: [CGPoint] = [NSEvent.mouseLocation]
        if let aiCG = state.cursorPoint {
            pts.append(appKitPoint(fromCGPoint: aiCG))
        }
        return pts
    }

    /// Pops the animated Hercai mascot smoothly into a clean open spot away from the mouse/AI cursor.
    public func showMascot(mood: HercaiMascotMood, speech: String? = nil, autoHideAfter: Double? = nil) {
        guard state.isMascotEnabled else {
            dismissMascot(celebrateFirst: false)
            return
        }

        mascotDismissTask?.cancel()
        mascotDismissTask = nil
        mascotOrderOutTask?.cancel()
        mascotOrderOutTask = nil
        mascotCelebrationTask?.cancel()
        mascotCelebrationTask = nil

        guard let screen = activeMascotScreen() else { return }
        let currentOrigin = (state.isMascotPresented && mascotPanel?.isVisible == true) ? mascotPanel?.frame.origin : nil
        let avoidPts = avoidAppKitPointsForMascot()
        let placement = Self.bestOpenMascotFrame(
            visibleFrame: screen.visibleFrame,
            panelSize: Self.mascotPanelSize,
            avoidAppKitPoints: avoidPts,
            currentOrigin: currentOrigin
        )

        state.mascotMood = mood
        state.mascotIsOnRightEdge = placement.isOnRightEdge
        if let speech {
            let trimmed = speech.trimmingCharacters(in: .whitespacesAndNewlines)
            state.mascotSpeechText = trimmed.isEmpty ? nil : String(trimmed.prefix(110))
        } else if mood == .listening || mood == .thinking || mood == .happy {
            state.mascotSpeechText = nil
        }

        let panel: NSPanel
        if let existing = mascotPanel {
            panel = existing
        } else {
            let created = NSPanel(
                contentRect: placement.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.ignoresMouseEvents = true
            created.level = .screenSaver
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            created.contentView = NSHostingView(rootView: FloatingDesktopMascotView(state: state))
            self.mascotPanel = created
            panel = created
        }

        let wasPresented = state.isMascotPresented && panel.isVisible
        if wasPresented {
            if hypot(panel.frame.origin.x - placement.frame.origin.x, panel.frame.origin.y - placement.frame.origin.y) > 12 {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.38
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    panel.animator().setFrame(placement.frame, display: true)
                }
            }
            if mood == .happy {
                state.mascotBurstNonce += 1
            }
        } else {
            panel.setFrame(placement.frame, display: true)
            panel.orderFrontRegardless()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                withAnimation(.spring(response: 0.44, dampingFraction: 0.70)) {
                    self.state.isMascotPresented = true
                    self.state.mascotBurstNonce += 1
                }
            }
        }

        if let aiCG = state.cursorPoint {
            updateMascotGaze(towardAppKitPoint: appKitPoint(fromCGPoint: aiCG), mascotFrame: placement.frame)
        } else {
            updateMascotGaze(towardAppKitPoint: NSEvent.mouseLocation, mascotFrame: placement.frame)
        }

        if let delay = autoHideAfter, delay > 0 {
            mascotDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int((delay * 1000).rounded())))
                guard !Task.isCancelled else { return }
                self?.dismissMascot(celebrateFirst: false)
            }
        }
    }

    /// Updates the mascot's eye gaze toward the AI cursor and smoothly dodges to another open corner if approached.
    public func updateMascotTracking(forCursorCGPoint cgPoint: CGPoint) {
        guard state.isMascotEnabled, let panel = mascotPanel, state.isMascotPresented else { return }
        let targetAppKit = appKitPoint(fromCGPoint: cgPoint)
        updateMascotGaze(towardAppKitPoint: targetAppKit, mascotFrame: panel.frame)

        let now = Date()
        guard now.timeIntervalSince(lastMascotDodgeTime) >= 0.42 else { return }
        guard let screen = activeMascotScreen() else { return }

        let placement = Self.bestOpenMascotFrame(
            visibleFrame: screen.visibleFrame,
            panelSize: Self.mascotPanelSize,
            avoidAppKitPoints: [targetAppKit, NSEvent.mouseLocation],
            currentOrigin: panel.frame.origin
        )
        let moved = hypot(panel.frame.origin.x - placement.frame.origin.x, panel.frame.origin.y - placement.frame.origin.y)
        if moved > 24 {
            lastMascotDodgeTime = now
            state.mascotIsOnRightEdge = placement.isOnRightEdge
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.40
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(placement.frame, display: true)
            }
            updateMascotGaze(towardAppKitPoint: targetAppKit, mascotFrame: placement.frame)
        }
    }

    private func updateMascotGaze(towardAppKitPoint target: CGPoint, mascotFrame: CGRect) {
        let mascotCenter = CGPoint(
            x: mascotFrame.minX + (state.mascotIsOnRightEdge ? mascotFrame.width - 54 : 54),
            y: mascotFrame.minY + 54
        )
        let dx = target.x - mascotCenter.x
        let dy = mascotCenter.y - target.y // flip AppKit Y -> SwiftUI screen Y
        let dist = max(1, hypot(dx, dy))
        let normX = max(-1.0, min(1.0, dx / min(dist, 360)))
        let normY = max(-1.0, min(1.0, dy / min(dist, 360)))
        state.mascotGazeVector = CGPoint(x: normX, y: normY)
    }

    /// Smoothly animates the floating mascot out of view (optionally doing a quick happy cheer first!).
    public func dismissMascot(celebrateFirst: Bool = false) {
        mascotDismissTask?.cancel()
        mascotDismissTask = nil
        mascotCelebrationTask?.cancel()
        mascotCelebrationTask = nil

        guard state.isMascotPresented || mascotPanel?.isVisible == true else { return }

        if celebrateFirst && state.isMascotPresented {
            state.mascotMood = .happy
            state.mascotBurstNonce += 1
            mascotCelebrationTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1150))
                guard !Task.isCancelled else { return }
                self?.performMascotAnimatedExit()
            }
            return
        }

        performMascotAnimatedExit()
    }

    private func performMascotAnimatedExit() {
        mascotOrderOutTask?.cancel()
        mascotOrderOutTask = nil
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            state.isMascotPresented = false
        }
        mascotOrderOutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled, let self, !self.state.isMascotPresented else { return }
            self.mascotPanel?.orderOut(nil)
            self.state.mascotSpeechText = nil
        }
    }

    private func setCursorBubble(_ content: CursorBubbleContent, autoDismissAfter seconds: Double) {
        bubbleDismissTask?.cancel()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
            state.cursorBubble = content
        }
        bubbleDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                if self?.state.cursorBubble == content {
                    self?.state.cursorBubble = nil
                }
            }
        }
    }

    private func createPanelsForAllScreens() {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.height ?? 900
        guard !screens.isEmpty else { return }

        for screen in screens {
            // Convert AppKit bottom-left screen.frame into exact global CG/AX top-left coordinates
            let cgFrame: CGRect
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                cgFrame = CGDisplayBounds(CGDirectDisplayID(num.uint32Value))
            } else {
                cgFrame = CGRect(
                    x: screen.frame.minX,
                    y: primaryHeight - screen.frame.maxY,
                    width: screen.frame.width,
                    height: screen.frame.height
                )
            }

            let panel = NSPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.contentView = NSHostingView(
                rootView: OverlayCanvasView(
                    state: state,
                    screenCGFrame: cgFrame
                )
            )
            panel.setFrame(screen.frame, display: true)
            panels.append(panel)
        }

        // Dedicated interactive AMOLED Notch panel flush at y = 0 on primary MacBook screen
        // Sits just above the menu bar / physical notch and below NSPopover (.popUpMenu)
        // so the gear-anchored popover opens cleanly in front of the notch!
        if let primary = screens.first {
            let leftAux = primary.auxiliaryTopLeftArea?.width ?? 0
            let rightAux = primary.auxiliaryTopRightArea?.width ?? 0
            let notchW: CGFloat = (leftAux > 0 && rightAux > 0)
                ? max(160, primary.frame.width - leftAux - rightAux)
                : 0
            let notchH: CGFloat = primary.safeAreaInsets.top
            self.physicalNotchWidth = notchW
            self.physicalNotchHeight = notchH

            let initialHeight: CGFloat = state.isNotchExpanded ? 148 : max(30, (notchH > 16 ? notchH : 28) + 2)
            let initialWidth: CGFloat = state.isNotchExpanded ? 410 : ((notchW > 80 ? notchW + 92 : 136) + 12)
            let notchFrame = NSRect(
                x: primary.frame.midX - initialWidth / 2.0,
                y: primary.frame.maxY - initialHeight,
                width: initialWidth,
                height: initialHeight
            )
            let nPanel = KeyableNotchPanel(
                contentRect: notchFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            nPanel.isOpaque = false
            nPanel.backgroundColor = .clear
            nPanel.hasShadow = false
            nPanel.ignoresMouseEvents = true
            nPanel.acceptsMouseMovedEvents = true
            nPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
            nPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            nPanel.contentView = NSHostingView(
                rootView: InteractiveNotchContainerView(
                    state: state,
                    physicalNotchWidth: notchW,
                    physicalNotchHeight: notchH,
                    onToggleMic: { [weak self] in self?.onToggleMicrophone?() },
                    onStop: { [weak self] in self?.onStopPressed?() },
                    onSubmitAsk: { [weak self] text in self?.onSubmitAsk?(text) },
                    onGearClick: { [weak self] anchor in self?.onGearButtonClicked?(anchor) },
                    onGearAnchorReady: { [weak self] anchor in self?.gearAnchorView = anchor },
                    onExpandedChanged: { [weak self] in self?.updateNotchPanelFrame() }
                )
            )
            nPanel.setFrame(notchFrame, display: true)
            self.notchPanel = nPanel
            startNotchHitTestMonitors()
            refreshNotchMouseInteractivity()
        }
    }
}

/// Precision Freefall / Figma-inspired multiplayer AI pointer with razor-sharp (0,0) hotspot
/// and crisp curved inner tail bevel.
private struct AICursorPointerShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: w * 0.24, y: h * 0.94))
        path.addQuadCurve(
            to: CGPoint(x: w * 0.45, y: h * 0.56),
            control: CGPoint(x: w * 0.31, y: h * 0.70)
        )
        path.addQuadCurve(
            to: CGPoint(x: w * 0.94, y: h * 0.41),
            control: CGPoint(x: w * 0.67, y: h * 0.48)
        )
        path.closeSubpath()
        return path
    }
}

private enum CursorVisualMood: Equatable {
    case listening
    case thinking
    case acting
    case clicking
    case paused
    case error
    case success

    var primaryColor: Color {
        switch self {
        case .listening: return Color(red: 0.22, green: 0.74, blue: 0.97)  // #38BDF8 Sky Cyan
        case .thinking:  return Color(red: 0.66, green: 0.33, blue: 0.97)  // #A855F7 Electric Violet
        case .acting:    return Color(red: 0.96, green: 0.22, blue: 0.20)  // #F53833 Hercai Flame Red
        case .clicking:  return Color(red: 1.00, green: 0.35, blue: 0.30)  // #FF594D Hot Click Flash
        case .paused:    return Color(red: 0.96, green: 0.68, blue: 0.14)  // #F5AD24 Warm Amber
        case .error:     return Color(red: 0.94, green: 0.22, blue: 0.22)  // #EF3838 Alert Crimson
        case .success:   return Color(red: 0.18, green: 0.80, blue: 0.44)  // #2ECC71 Emerald
        }
    }

    var secondaryColor: Color {
        switch self {
        case .listening: return Color(red: 0.15, green: 0.39, blue: 0.92)  // #2563EB Royal Blue
        case .thinking:  return Color(red: 0.43, green: 0.16, blue: 0.85)  // #6D28D9 Deep Indigo
        case .acting:    return Color(red: 0.75, green: 0.10, blue: 0.12)  // #BF1A1F Deep Red
        case .clicking:  return Color(red: 0.86, green: 0.15, blue: 0.15)  // #DC2626
        case .paused:    return Color(red: 0.80, green: 0.45, blue: 0.04)  // #CC730A Deep Amber
        case .error:     return Color(red: 0.68, green: 0.08, blue: 0.10)  // #AD141A Dark Crimson
        case .success:   return Color(red: 0.09, green: 0.58, blue: 0.31)  // #16944F Deep Emerald
        }
    }

    var cornerBadgeIcon: String {
        switch self {
        case .listening: return "mic.fill"
        case .thinking:  return "sparkles"
        case .acting:    return "bolt.fill"
        case .clicking:  return "cursorarrow.click.2"
        case .paused:    return "pause.fill"
        case .error:     return "exclamationmark"
        case .success:   return "checkmark"
        }
    }

    var cornerBadgeBackground: Color {
        switch self {
        case .listening: return Color(red: 0.15, green: 0.45, blue: 0.95)
        case .thinking:  return Color(red: 0.52, green: 0.22, blue: 0.92)
        case .acting:    return Color(red: 0.86, green: 0.15, blue: 0.15)
        case .clicking:  return Color(red: 0.96, green: 0.26, blue: 0.22)
        case .paused:    return Color(red: 0.85, green: 0.52, blue: 0.06)
        case .error:     return Color(red: 0.86, green: 0.12, blue: 0.14)
        case .success:   return Color(red: 0.12, green: 0.68, blue: 0.36)
        }
    }
}

private struct HorizontalShakeEffect: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let translation = sin(animatableData * .pi * 6) * 5.5 * (1.0 - min(1.0, animatableData))
        return ProjectionTransform(CGAffineTransform(translationX: translation, y: 0))
    }
}

private struct RippleRingView: View {
    let color: Color
    @State private var expanded = false

    var body: some View {
        Circle()
            .stroke(color.opacity(expanded ? 0.0 : 0.78), lineWidth: expanded ? 0.7 : 1.7)
            .frame(width: expanded ? 34 : 8, height: expanded ? 34 : 8)
            .onAppear {
                withAnimation(.timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.34)) {
                    expanded = true
                }
            }
    }
}

/// Compact frosted-glass floating speech / shortcut keycap / reply box beside the AI cursor.
private struct CursorFloatingBubbleView: View {
    let content: CursorBubbleContent
    let accent: Color

    private let darkSurface = Color(red: 0.082, green: 0.086, blue: 0.098)
    private let keycapFill = Color.white.opacity(0.11)

    var body: some View {
        Group {
            switch content {
            case .shortcut(let keys):
                HStack(spacing: 4) {
                    ForEach(Array(keys.enumerated()), id: \.offset) { idx, rawKey in
                        if idx > 0 {
                            Text("+")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.38))
                        }
                        Text(Self.prettyKeySymbol(rawKey))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(keycapFill))
                            .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous).stroke(.white.opacity(0.14), lineWidth: 0.7))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

            case .typing(let text):
                HStack(spacing: 5.5) {
                    Image(systemName: "text.cursor")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                    Text("“\(text)”")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(2)
                        .frame(maxWidth: 210, alignment: .leading)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)

            case .reply(let text):
                HStack(alignment: .top, spacing: 6.5) {
                    Circle()
                        .fill(accent)
                        .frame(width: 5.5, height: 5.5)
                        .padding(.top, 4.5)
                    Text(text)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 224, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)

            case .status(let icon, let text):
                HStack(spacing: 5.5) {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(text)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(2)
                        .frame(maxWidth: 208, alignment: .leading)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(darkSurface.opacity(0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.18), accent.opacity(0.35)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
        )
        .shadow(color: .black.opacity(0.38), radius: 10, y: 4)
        .transition(.scale(scale: 0.92, anchor: .topLeading).combined(with: .opacity))
    }

    private static func prettyKeySymbol(_ raw: String) -> String {
        switch raw.lowercased() {
        case "cmd", "command", "⌘": return "⌘"
        case "shift", "⇧": return "⇧"
        case "opt", "option", "alt", "⌥": return "⌥"
        case "ctrl", "control", "⌃": return "⌃"
        case "return", "enter": return "⏎"
        case "tab": return "⇥"
        case "space": return "Space"
        case "delete", "backspace": return "⌫"
        case "esc", "escape": return "ESC"
        case "left": return "←"
        case "right": return "→"
        case "up": return "↑"
        case "down": return "↓"
        default: return raw.uppercased()
        }
    }
}

/// Sky / SkyDive-inspired compact, minimalist AI cursor:
/// razor-clean 18.5x20pt pointer + frosted obsidian micro-pill with integrated live status indicator.
private struct DedicatedAICursorView: View {
    let label: String
    let mood: CursorVisualMood
    let isClicking: Bool
    let audioLevel: Float
    let tiltDegrees: Double
    let errorShakeCount: Int
    let bubble: CursorBubbleContent?
    let flipBubbleLeft: Bool
    let flipBubbleUp: Bool

    @State private var shakeProgress: CGFloat = 0
    @State private var successPopScale: CGFloat = 1.0
    private let darkSurface = Color(red: 0.080, green: 0.084, blue: 0.095)

    private var accent: Color { mood.primaryColor }

    var body: some View {
        let needsLiveTimeline = (mood == .thinking || mood == .listening || mood == .paused)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !needsLiveTimeline)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let spinAngle: Double = (t * 260.0).truncatingRemainder(dividingBy: 360.0)
            let breathe: Double = 0.5 + 0.5 * sin(t * 3.2)
            let voiceEnergy = Double(min(1.0, max(0.0, audioLevel)))

            ZStack(alignment: .topLeading) {
                // 1. Subtle whisper-soft tip glow (only intensifies smoothly on click)
                Circle()
                    .fill(accent.opacity(isClicking ? 0.38 : 0.14))
                    .frame(width: isClicking ? 26 : 16, height: isClicking ? 26 : 16)
                    .blur(radius: 5)
                    .offset(x: -5, y: -4)

                // 2. Clean, compact SkyDive-style pointer arrow (18.5 x 20pt)
                ZStack {
                    AICursorPointerShape()
                        .stroke(.black.opacity(0.42), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    AICursorPointerShape()
                        .fill(
                            LinearGradient(
                                colors: [mood.primaryColor, mood.secondaryColor],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    AICursorPointerShape()
                        .stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                }
                .frame(width: 18.5, height: 20)
                .rotationEffect(.degrees(tiltDegrees * 0.7), anchor: .topLeading)
                .scaleEffect(isClicking ? 0.84 : successPopScale, anchor: .topLeading)
                .shadow(color: .black.opacity(0.32), radius: 3.5, y: 1.5)
                .modifier(HorizontalShakeEffect(animatableData: shakeProgress))

                // 3. Compact frosted micro-pill (or floating bubble) cleanly tucked beside pointer
                if let bubble {
                    CursorFloatingBubbleView(content: bubble, accent: accent)
                        .offset(
                            x: flipBubbleLeft ? -236 : 20,
                            y: flipBubbleUp ? -54 : 15
                        )
                } else {
                    HStack(spacing: 5) {
                        compactStatusGlyph(spinAngle: spinAngle, breathe: breathe, voiceEnergy: voiceEnergy)

                        if !label.isEmpty {
                            Text(String(label.prefix(20)))
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.94))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(darkSurface.opacity(0.92))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.18), accent.opacity(0.45)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(color: .black.opacity(0.34), radius: 6, y: 2)
                    .offset(x: flipBubbleLeft ? -104 : 17, y: 15)
                }
            }
        }
        .animation(.spring(response: 0.16, dampingFraction: 0.74), value: isClicking)
        .animation(.easeInOut(duration: 0.20), value: mood)
        .animation(.easeOut(duration: 0.08), value: tiltDegrees)
        .onChange(of: errorShakeCount) { _, _ in
            shakeProgress = 0
            withAnimation(.easeOut(duration: 0.40)) {
                shakeProgress = 1
            }
        }
        .onChange(of: mood) { _, newMood in
            if newMood == .success {
                withAnimation(.spring(response: 0.18, dampingFraction: 0.62)) {
                    successPopScale = 1.10
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.76)) {
                        successPopScale = 1.0
                    }
                }
            } else if newMood == .error {
                shakeProgress = 0
                withAnimation(.easeOut(duration: 0.40)) {
                    shakeProgress = 1
                }
            }
        }
    }

    @ViewBuilder
    private func compactStatusGlyph(spinAngle: Double, breathe: Double, voiceEnergy: Double) -> some View {
        switch mood {
        case .thinking:
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.16), lineWidth: 1.3)
                Circle()
                    .trim(from: 0, to: 0.62)
                    .stroke(accent, style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
                    .rotationEffect(.degrees(spinAngle))
            }
            .frame(width: 8.5, height: 8.5)

        case .listening:
            HStack(spacing: 1.4) {
                ForEach(0..<3, id: \.self) { i in
                    let wave = 0.38 + 0.62 * abs(sin(breathe * .pi + Double(i) * 1.1))
                    let h = max(3.0, min(9.0, (3.2 + voiceEnergy * 5.8) * wave))
                    Capsule()
                        .fill(accent)
                        .frame(width: 1.6, height: h)
                }
            }
            .frame(height: 9)

        case .success:
            Image(systemName: "checkmark")
                .font(.system(size: 7.5, weight: .black))
                .foregroundStyle(accent)

        case .error:
            Image(systemName: "exclamationmark")
                .font(.system(size: 7.5, weight: .black))
                .foregroundStyle(accent)

        case .paused:
            Image(systemName: "pause.fill")
                .font(.system(size: 6.5, weight: .bold))
                .foregroundStyle(accent.opacity(0.75 + breathe * 0.25))

        case .acting, .clicking:
            Circle()
                .fill(accent)
                .frame(width: 5.5, height: 5.5)
                .scaleEffect(isClicking ? 1.25 : 1.0)
        }
    }
}

struct OverlayCanvasView: View {
    let state: OverlayState
    let screenCGFrame: CGRect

    private let flatRed = Color(red: 0.725, green: 0.110, blue: 0.110)      // #B91C1C
    private let brightRed = Color(red: 0.863, green: 0.149, blue: 0.149)    // #DC2626

    private func toLocal(_ globalPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: globalPoint.x - screenCGFrame.minX,
            y: globalPoint.y - screenCGFrame.minY
        )
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Skydive-style On-Screen Guidance Annotations (glowing frame + pointer arrow + callout note)
                ForEach(state.annotations) { annotation in
                    if annotation.targetRect.intersects(screenCGFrame) {
                        let localRect = CGRect(
                            x: annotation.targetRect.minX - screenCGFrame.minX,
                            y: annotation.targetRect.minY - screenCGFrame.minY,
                            width: annotation.targetRect.width,
                            height: annotation.targetRect.height
                        )
                        GuidanceAnnotationCalloutView(
                            localRect: localRect,
                            note: annotation.note,
                            stepNumber: annotation.stepNumber,
                            canvasSize: geo.size,
                            accent: brightRed
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }

                if let rect = state.highlightRect, rect.intersects(screenCGFrame) {
                    let localMid = toLocal(CGPoint(x: rect.midX, y: rect.midY))
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(brightRed, lineWidth: 2.5)
                            .background(RoundedRectangle(cornerRadius: 8).fill(flatRed.opacity(0.15)))
                            .frame(width: rect.width + 8, height: rect.height + 8)

                        if let label = state.highlightLabel, !label.isEmpty {
                            Text(label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(flatRed))
                                .offset(y: -24)
                        }
                    }
                    .position(x: localMid.x, y: localMid.y)
                    .animation(.spring(duration: 0.24), value: rect)
                }

                // Subtle whisper-soft motion trail behind the gliding AI cursor
                ForEach(Array(state.cursorTrail.suffix(4).enumerated()), id: \.element.id) { idx, dot in
                    if screenCGFrame.insetBy(dx: -24, dy: -24).contains(dot.point) {
                        let local = toLocal(dot.point)
                        let frac = Double(idx + 1) / 4.0
                        Circle()
                            .fill(cursorMood.primaryColor.opacity(frac * 0.22))
                            .frame(width: 2.5 + frac * 3.0, height: 2.5 + frac * 3.0)
                            .blur(radius: 0.9)
                            .position(x: local.x + 2, y: local.y + 3)
                    }
                }

                ForEach(state.clickRipples) { ripple in
                    if screenCGFrame.insetBy(dx: -40, dy: -40).contains(ripple.point) {
                        let local = toLocal(ripple.point)
                        RippleRingView(color: cursorMood.primaryColor)
                            .position(x: local.x, y: local.y)
                    }
                }

                if let cursor = state.cursorPoint,
                   screenCGFrame.insetBy(dx: -320, dy: -160).contains(cursor) {
                    let local = toLocal(cursor)
                    DedicatedAICursorView(
                        label: state.cursorLabel,
                        mood: cursorMood,
                        isClicking: state.isCursorClicking,
                        audioLevel: state.audioLevel,
                        tiltDegrees: state.cursorTiltDegrees,
                        errorShakeCount: state.cursorErrorShakeCount,
                        bubble: state.cursorBubble,
                        flipBubbleLeft: local.x > geo.size.width - 310,
                        flipBubbleUp: local.y > geo.size.height - 150
                    )
                    .fixedSize()
                    .offset(x: local.x, y: local.y)
                }
            }
        }
        .ignoresSafeArea()
    }

    private var cursorMood: CursorVisualMood {
        if state.isCursorClicking {
            return .clicking
        }
        if let feedback = state.cursorFeedback {
            switch feedback {
            case .error: return .error
            case .success: return .success
            }
        }
        switch state.agentState {
        case .thinking: return .thinking
        case .acting: return .acting
        case .listening: return .listening
        case .error: return .error
        case .paused, .awaitingApproval, .idle:
            return .paused
        }
    }

    private var statusColor: Color {
        cursorMood.primaryColor
    }
}

private final class KeyableNotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private struct InteractiveNotchContainerView: View {
    @Bindable var state: OverlayState
    let physicalNotchWidth: CGFloat
    let physicalNotchHeight: CGFloat
    let onToggleMic: () -> Void
    let onStop: () -> Void
    let onSubmitAsk: (String) -> Void
    let onGearClick: (NSView) -> Void
    let onGearAnchorReady: (NSView) -> Void
    let onExpandedChanged: () -> Void

    private let flatRed = Color(red: 0.725, green: 0.110, blue: 0.110)
    private let brightRed = Color(red: 0.863, green: 0.149, blue: 0.149)

    var body: some View {
        VStack(spacing: 0) {
            BoringNotchHUD(
                state: state,
                statusColor: statusColor,
                brightRed: brightRed,
                physicalNotchWidth: physicalNotchWidth,
                physicalNotchHeight: physicalNotchHeight,
                onToggleMic: onToggleMic,
                onStop: onStop,
                onSubmitAsk: onSubmitAsk,
                onGearClick: onGearClick,
                onGearAnchorReady: onGearAnchorReady
            )
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.clear)
        .ignoresSafeArea()
        .onChange(of: state.isNotchExpanded) { _, isExpanded in
            if isExpanded {
                onExpandedChanged()
            }
        }
    }

    private var statusColor: Color {
        switch state.agentState {
        case .idle: return flatRed
        case .listening: return brightRed
        case .thinking: return .orange
        case .acting: return flatRed
        case .awaitingApproval: return .yellow
        case .paused: return .gray
        case .error: return brightRed
        }
    }
}

/// Authentic boring.notch silhouette: flush at y = 0 with inverted concave top ears
/// curving smoothly into the MacBook display bezel and soft rounded bottom corners.
private struct BoringNotchShape: Shape {
    var topEarRadius: CGFloat = 12
    var bottomCornerRadius: CGFloat = 20

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topEarRadius, bottomCornerRadius) }
        set {
            topEarRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let tr = min(topEarRadius, w * 0.14, h * 0.45)
        let br = min(bottomCornerRadius, (w - tr * 2) * 0.45, h * 0.65)

        var path = Path()
        // Start at top-left outer ear flush with y = 0
        path.move(to: CGPoint(x: 0, y: 0))
        // Concave top-left ear curving down into the left vertical wall
        path.addQuadCurve(
            to: CGPoint(x: tr, y: tr),
            control: CGPoint(x: tr, y: 0)
        )
        // Left vertical edge down to bottom-left corner
        path.addLine(to: CGPoint(x: tr, y: h - br))
        // Rounded bottom-left corner
        path.addQuadCurve(
            to: CGPoint(x: tr + br, y: h),
            control: CGPoint(x: tr, y: h)
        )
        // Flat bottom edge
        path.addLine(to: CGPoint(x: w - tr - br, y: h))
        // Rounded bottom-right corner
        path.addQuadCurve(
            to: CGPoint(x: w - tr, y: h - br),
            control: CGPoint(x: w - tr, y: h)
        )
        // Right vertical edge up to concave top-right ear
        path.addLine(to: CGPoint(x: w - tr, y: tr))
        // Concave top-right ear curving out to top-right flush with y = 0
        path.addQuadCurve(
            to: CGPoint(x: w, y: 0),
            control: CGPoint(x: w - tr, y: 0)
        )
        path.closeSubpath()
        return path
    }
}

/// Pure AMOLED #000000 boring.notch extension anchored directly at y = 0 with zero border lines
/// and zero drop shadows. Displays Hercai's wordmark logo on the left flank, clickable Mic toggle + ESC
/// on the right flank, and live `|||-||--||` waveform + spoken transcript directly beneath the camera.
private struct BoringNotchHUD: View {
    @Bindable var state: OverlayState
    let statusColor: Color
    let brightRed: Color
    let physicalNotchWidth: CGFloat
    let physicalNotchHeight: CGFloat
    let onToggleMic: () -> Void
    let onStop: () -> Void
    let onSubmitAsk: (String) -> Void
    let onGearClick: (NSView) -> Void
    let onGearAnchorReady: (NSView) -> Void

    @State private var spinAngle: Double = 0
    @State private var gearHover: Bool = false
    @State private var logoHover: Bool = false
    @State private var localGearAnchor: NSView?
    @FocusState private var askFieldFocused: Bool

    private let barWeights: [Double] = [0.35, 0.68, 0.92, 0.55, 1.0, 0.78, 0.96, 0.52, 0.85, 0.62, 0.34]
    private let barSpeeds: [Double]  = [4.4,  5.9,  7.1,  5.0,  7.6, 6.2,  7.3,  5.4,  6.7,  5.5,  4.5]
    private let barPhases: [Double]  = [0.0,  0.8,  1.6,  2.5,  0.4, 2.0,  1.1,  3.0,  0.7,  2.3,  1.4]

    private var hasPhysicalNotch: Bool {
        physicalNotchWidth > 80 && physicalNotchHeight > 16
    }

    private var cleanTranscript: String {
        let t = state.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        let localizedListening = HercaiL10n.t("Dinliyorum...", lang: state.languageCode).lowercased()
        if lower == "dinliyorum..." || lower == "dinleniyor..." || lower == "listening..." || lower == localizedListening {
            return ""
        }
        return t
    }

    private var notchBodyWidth: CGFloat {
        if !state.isNotchPresented {
            // Retracted flush inside the physical MacBook hardware notch!
            return hasPhysicalNotch ? physicalNotchWidth : 96
        }
        if !state.isNotchExpanded {
            return hasPhysicalNotch ? (physicalNotchWidth + 92) : 136
        }
        let baseNotch = hasPhysicalNotch ? (physicalNotchWidth + 180) : 340
        return min(388, max(340, baseNotch))
    }

    var body: some View {
        let topClearance = hasPhysicalNotch ? physicalNotchHeight : 28
        let presented = state.isNotchPresented
        let expanded = state.isNotchExpanded
        let earRadius: CGFloat = expanded ? 11 : (presented ? 10 : 6)
        let shape = BoringNotchShape(topEarRadius: earRadius, bottomCornerRadius: expanded ? 22 : 14)

        VStack(spacing: 0) {
            if !presented {
                // Collapsed inside the hardware notch
                Color.clear
                    .frame(height: topClearance)
            } else if !expanded {
                // Compact persistent AMOLED Dynamic Island wing bar fused around the physical MacBook notch:
                // Left wing = red H logo (tap to listen), Right wing = gear icon (tap to open Tray Popover below gear)
                HStack(spacing: 0) {
                    Button(action: onToggleMic) {
                        ZStack(alignment: .bottomTrailing) {
                            if let mark = state.markImage {
                                Image(nsImage: mark)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 15, height: 15)
                            } else {
                                Circle().fill(brightRed).frame(width: 7, height: 7)
                            }
                            if state.isVoiceListening && state.requireWakeWord {
                                Circle()
                                    .fill(Color(red: 0.18, green: 0.82, blue: 0.45))
                                    .frame(width: 5, height: 5)
                                    .offset(x: 2, y: 1)
                            }
                        }
                        .frame(width: 24, height: 22)
                        .background(RoundedRectangle(cornerRadius: 6).fill(logoHover ? Color.white.opacity(0.12) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { logoHover = $0 }
                    .notchPointerCursor()
                    .help(HercaiL10n.t("Hercai — Dinlemeyi başlat", lang: state.languageCode))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.leading, earRadius + 2)

                    if hasPhysicalNotch {
                        Color.clear
                            .frame(width: physicalNotchWidth, height: topClearance)
                    } else {
                        Spacer(minLength: 16)
                    }

                    Button {
                        if let anchor = localGearAnchor {
                            onGearClick(anchor)
                        }
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(gearHover ? .white : .white.opacity(0.76))
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(gearHover ? Color.white.opacity(0.14) : Color.clear)
                            )
                            .background(
                                GearAnchorRepresentable { view in
                                    localGearAnchor = view
                                    onGearAnchorReady(view)
                                }
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { gearHover = $0 }
                    .notchPointerCursor()
                    .help(HercaiL10n.t("Hercai Menüsü", lang: state.languageCode))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.trailing, earRadius + 2)
                }
                .frame(height: topClearance)
            } else {
            // Top wing row flanking the physical MacBook webcam
            HStack(spacing: 0) {
                // Left flank: Hercai's real wordmark logo (`H hercai`)
                HStack(spacing: 6) {
                    if let wm = state.wordmarkImage {
                        Image(nsImage: wm)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(height: 14)
                    } else {
                        Circle().fill(statusColor).frame(width: 6, height: 6)
                        Text("hercai")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, earRadius + 10)

                // Exact reserved hardware camera dead-zone (on notched MacBooks)
                if hasPhysicalNotch {
                    Color.clear
                        .frame(width: physicalNotchWidth, height: topClearance)
                }

                // Right flank: Interactive Microphone toggle + optional Gear menu + ESC stop pill
                HStack(spacing: 5) {
                    Button(action: onToggleMic) {
                        Image(systemName: state.isVoiceListening ? "mic.fill" : "mic.slash.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(state.isVoiceListening ? .white : .white.opacity(0.55))
                            .frame(width: 22, height: 20)
                            .background(
                                Capsule().fill(state.isVoiceListening ? brightRed : Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                    .notchPointerCursor()
                    .help(HercaiL10n.t(state.isVoiceListening ? "Mikrofonu kapat" : "Mikrofonu aç", lang: state.languageCode))

                    if state.presentationMode == .dynamicIsland {
                        Button {
                            if let anchor = localGearAnchor {
                                onGearClick(anchor)
                            }
                        } label: {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(width: 20, height: 20)
                                .background(Capsule().fill(Color.white.opacity(0.09)))
                                .background(
                                    GearAnchorRepresentable { view in
                                        localGearAnchor = view
                                        onGearAnchorReady(view)
                                    }
                                )
                        }
                        .buttonStyle(.plain)
                        .notchPointerCursor()
                        .help(HercaiL10n.t("Hercai Menüsü", lang: state.languageCode))
                    }

                    Button(action: onStop) {
                        Text("ESC")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.09)))
                    }
                    .buttonStyle(.plain)
                    .notchPointerCursor()
                    .help(HercaiL10n.t("Durdur ve gizle", lang: state.languageCode))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, earRadius + 10)
            }
            .frame(height: topClearance)

            // Pure AMOLED black body directly beneath the physical camera notch
            VStack(spacing: 5) {
                HStack(spacing: 10) {
                    if state.agentState == .listening && state.isVoiceListening {
                        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                            let t = timeline.date.timeIntervalSinceReferenceDate
                            let energy = Double(max(0.0, min(1.0, state.audioLevel)))
                            HStack(spacing: 2.6) {
                                ForEach(0..<barWeights.count, id: \.self) { idx in
                                    let wave = (sin(t * barSpeeds[idx] + barPhases[idx]) + 1.0) * 0.5
                                    let norm = min(1.0, max(0.14, 0.16 + wave * 0.20 * barWeights[idx] + energy * (0.35 + wave * 0.65) * barWeights[idx] * 1.25))
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: [.white.opacity(0.95), brightRed],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                        )
                                        .frame(width: 2.5, height: max(4, CGFloat(norm) * 18))
                                }
                            }
                            .frame(height: 18)
                        }
                    } else if state.agentState.isBusy {
                        ZStack {
                            Circle()
                                .stroke(.white.opacity(0.14), lineWidth: 1.8)
                                .frame(width: 14, height: 14)
                            Circle()
                                .trim(from: 0, to: 0.65)
                                .stroke(brightRed, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                                .frame(width: 14, height: 14)
                                .rotationEffect(.degrees(spinAngle))
                                .onAppear {
                                    withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                                        spinAngle = 360
                                    }
                                }
                        }
                    } else {
                        Circle()
                            .fill(state.isVoiceListening ? brightRed : Color.white.opacity(0.35))
                            .frame(width: 6.5, height: 6.5)
                    }

                    Text(state.isVoiceListening
                         ? state.agentState.localizedTitle(language: state.languageCode)
                         : (state.agentState.isBusy ? state.agentState.localizedTitle(language: state.languageCode) : HercaiL10n.t(state.isAskBarOpen ? "Hercai’ye Sor" : "Mikrofon Kapalı", lang: state.languageCode)))
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.90))
                        .lineLimit(1)
                }

                if state.isAskBarOpen {
                    HStack(spacing: 8) {
                        TextField(HercaiL10n.t(state.agentState.isBusy ? "İşlemi yönlendir..." : "Hercai’ye sor...", lang: state.languageCode), text: $state.askInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white)
                            .focused($askFieldFocused)
                            .onSubmit {
                                let prompt = state.askInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !prompt.isEmpty else { return }
                                state.askInput = ""
                                state.isAskBarOpen = false
                                onSubmitAsk(prompt)
                            }

                        Button {
                            let prompt = state.askInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !prompt.isEmpty else { return }
                            state.askInput = ""
                            state.isAskBarOpen = false
                            onSubmitAsk(prompt)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(brightRed))
                        }
                        .buttonStyle(.plain)
                        .notchPointerCursor()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
                    .padding(.top, 2)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            askFieldFocused = true
                        }
                    }
                }

                if state.isPrivacyMasked {
                    Label(HercaiL10n.t("Gizlilik Kalkanı Aktif", lang: state.languageCode), systemImage: "lock.shield.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.yellow)
                } else if !cleanTranscript.isEmpty {
                    Text(cleanTranscript)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .contentTransition(.opacity)
                }
            }
            .padding(.horizontal, earRadius + 16)
            .padding(.top, 5)
            .padding(.bottom, 12)
            .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(width: notchBodyWidth)
        .background(shape.fill(Color.black))
        .clipShape(shape)
        .opacity(presented ? (state.isGhostingForClickThrough && expanded && !state.isAskBarOpen ? 0.22 : 1.0) : (hasPhysicalNotch ? 0.98 : 0.0))
        .animation(.easeOut(duration: 0.14), value: state.isGhostingForClickThrough)
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: state.isNotchPresented)
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: state.isNotchExpanded)
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: state.isAskBarOpen)
        .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.26), value: state.agentState)
        .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.26), value: state.isVoiceListening)
        .animation(.easeOut(duration: 0.18), value: cleanTranscript)
    }
}

@MainActor
private final class NotchPointerCoordinator {
    static let shared = NotchPointerCoordinator()
    private var activeCount: Int = 0

    func enter() {
        activeCount += 1
        NSCursor.pointingHand.set()
    }

    func exit() {
        activeCount = max(0, activeCount - 1)
        if activeCount == 0 {
            NSCursor.arrow.set()
        } else {
            NSCursor.pointingHand.set()
        }
    }
}

private struct NotchPointingHandTrackingView: NSViewRepresentable {
    func makeNSView(context: Context) -> NotchPointingHandNSView {
        NotchPointingHandNSView()
    }

    func updateNSView(_ nsView: NotchPointingHandNSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }

    final class NotchPointingHandNSView: NSView {
        private var trackingArea: NSTrackingArea?
        private var isInside: Bool = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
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
            NotchPointerCoordinator.shared.enter()
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.pointingHand.set()
        }

        override func mouseExited(with event: NSEvent) {
            guard isInside else { return }
            isInside = false
            NotchPointerCoordinator.shared.exit()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil && isInside {
                isInside = false
                NotchPointerCoordinator.shared.exit()
            }
        }
    }
}

private extension View {
    func notchPointerCursor() -> some View {
        background(NotchPointingHandTrackingView())
    }
}

/// Exposes the exact AppKit `NSView` behind the Dynamic Island gear icon so `NSPopover`
/// anchors its native top arrow pixel-for-pixel directly underneath the gear button.
private struct GearAnchorRepresentable: NSViewRepresentable {
    let onReady: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        DispatchQueue.main.async { onReady(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onReady(nsView) }
    }
}

/// Skydive-style On-Screen Guidance callout: glowing crimson target frame + pointer arrow + dark floating note card.
private struct GuidanceAnnotationCalloutView: View {
    let localRect: CGRect
    let note: String
    let stepNumber: Int?
    let canvasSize: CGSize
    let accent: Color

    @State private var pulse = false

    var body: some View {
        let placeAbove = localRect.maxY + 86 > canvasSize.height
        let clampedMidX = min(max(135, localRect.midX), max(135, canvasSize.width - 135))
        let noteY: CGFloat = placeAbove
            ? max(44, localRect.minY - 46)
            : min(canvasSize.height - 44, localRect.maxY + 46)
        let arrowStart = CGPoint(x: clampedMidX, y: placeAbove ? noteY + 18 : noteY - 18)
        let arrowEnd = CGPoint(x: localRect.midX, y: placeAbove ? localRect.minY - 5 : localRect.maxY + 5)

        ZStack(alignment: .topLeading) {
            // Glowing target outline
            RoundedRectangle(cornerRadius: 8)
                .fill(accent.opacity(0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(accent, lineWidth: 2.2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .stroke(accent.opacity(pulse ? 0.15 : 0.65), lineWidth: pulse ? 5.5 : 1.5)
                        .padding(-3)
                )
                .frame(width: localRect.width + 8, height: localRect.height + 8)
                .position(x: localRect.midX, y: localRect.midY)

            // Crisp curved vector pointer arrow from note card to target element
            Path { p in
                let midY = (arrowStart.y + arrowEnd.y) * 0.5
                p.move(to: arrowStart)
                p.addQuadCurve(
                    to: arrowEnd,
                    control: CGPoint(x: arrowStart.x, y: midY)
                )
                // Arrowhead chevron at arrowEnd
                let angle = atan2(arrowEnd.y - midY, arrowEnd.x - arrowStart.x)
                let headLen: CGFloat = 8
                p.move(to: arrowEnd)
                p.addLine(to: CGPoint(
                    x: arrowEnd.x - headLen * cos(angle - .pi / 6),
                    y: arrowEnd.y - headLen * sin(angle - .pi / 6)
                ))
                p.move(to: arrowEnd)
                p.addLine(to: CGPoint(
                    x: arrowEnd.x - headLen * cos(angle + .pi / 6),
                    y: arrowEnd.y - headLen * sin(angle + .pi / 6)
                ))
            }
            .stroke(accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            .shadow(color: .black.opacity(0.6), radius: 3)

            // Sleek AMOLED note card
            HStack(spacing: 8) {
                if let stepNumber {
                    Text("\(stepNumber)")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 19, height: 19)
                        .background(Circle().fill(accent))
                } else {
                    Image(systemName: "arrow.up.right.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(accent)
                }

                Text(note)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: 260)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(red: 0.055, green: 0.059, blue: 0.067).opacity(0.96))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(accent.opacity(0.72), lineWidth: 1.1)
            )
            .shadow(color: .black.opacity(0.55), radius: 14, y: 5)
            .position(x: clampedMidX, y: noteY)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

/// Interactive floating approval card anchored right beside the AI cursor when Hercai asks for user confirmation.
private struct CursorApprovalBubbleView: View {
    let action: AgentAction
    let languageCode: String
    let onApprove: () -> Void
    let onReject: () -> Void

    @State private var approveHover = false
    @State private var rejectHover = false

    private let darkSurface = Color(red: 0.085, green: 0.090, blue: 0.102)
    private let approveGreen = Color(red: 0.12, green: 0.68, blue: 0.36)
    private let highRiskRed = Color(red: 0.86, green: 0.15, blue: 0.17)
    private let mediumRiskAmber = Color(red: 0.94, green: 0.64, blue: 0.12)

    private var accent: Color {
        action.riskLevel == .high ? highRiskRed : mediumRiskAmber
    }

    private var riskBadgeText: String {
        HercaiL10n.t(action.riskLevel == .high ? "Yüksek Risk" : "Orta Risk", lang: languageCode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Header: Shield icon + "Onaylıyor musun?" + Risk pill
            HStack(spacing: 6) {
                Image(systemName: action.riskLevel == .high ? "exclamationmark.shield.fill" : "shield.lefthalf.filled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)

                Text(HercaiL10n.t("Onaylıyor musun?", lang: languageCode))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                Spacer(minLength: 4)

                Text(riskBadgeText)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(accent.opacity(0.16)))
            }

            // Action summary
            Text(action.localizedSummary(language: languageCode))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Clickable Approve / Reject buttons right next to cursor
            HStack(spacing: 7) {
                Button(action: onReject) {
                    HStack(spacing: 4.5) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                        Text(HercaiL10n.t("Reddet", lang: languageCode))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(rejectHover ? 0.98 : 0.78))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(rejectHover ? 0.16 : 0.09))
                    )
                }
                .buttonStyle(.plain)
                .onHover { rejectHover = $0 }
                .notchPointerCursor()

                Button(action: onApprove) {
                    HStack(spacing: 4.5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                        Text(HercaiL10n.t("Onayla", lang: languageCode))
                            .font(.system(size: 11.5, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(approveHover ? approveGreen.opacity(0.92) : approveGreen)
                    )
                }
                .buttonStyle(.plain)
                .onHover { approveHover = $0 }
                .notchPointerCursor()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(width: 272)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(darkSurface.opacity(0.97))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(accent.opacity(0.75), lineWidth: 1.15)
        )
        .shadow(color: .black.opacity(0.55), radius: 14, y: 5)
        .padding(6)
    }
}

// MARK: - Floating Click-Through Desktop Mascot Companion View

private struct FloatingDesktopMascotView: View {
    let state: OverlayState

    private let obsidianBg = Color(red: 0.072, green: 0.076, blue: 0.090)
    private let brightRed = Color(red: 0.863, green: 0.149, blue: 0.149)

    var body: some View {
        let align: HorizontalAlignment = state.mascotIsOnRightEdge ? .trailing : .leading

        VStack(alignment: align, spacing: 5) {
            Spacer(minLength: 0)

            // Minimal compact caption pill only while talking/replying
            if let speech = state.mascotSpeechText, !speech.isEmpty {
                HStack(spacing: 6) {
                    if state.mascotMood == .talking || state.speechLipSync.isSpeaking {
                        let pulse = CGFloat(state.speechLipSync.isSpeaking ? (0.85 + state.speechLipSync.energy * 0.55) : 1.0)
                        Circle()
                            .fill(brightRed)
                            .frame(width: 5.5, height: 5.5)
                            .scaleEffect(pulse)
                            .shadow(color: brightRed.opacity(0.75), radius: 3)
                    }
                    Text(speech)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(2)
                        .multilineTextAlignment(state.mascotIsOnRightEdge ? .trailing : .leading)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(obsidianBg.opacity(0.94))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.36), radius: 8, y: 3)
                .transition(.scale(scale: 0.90, anchor: state.mascotIsOnRightEdge ? .bottomTrailing : .bottomLeading).combined(with: .opacity))
            }

            // Studio-grade sculpted Hercai companion with 1:1 live lip-sync (82pt sweet spot)
            HercaiMascotView(
                mood: state.mascotMood,
                size: 82,
                showShadow: true,
                audioLevel: state.audioLevel,
                speechLipSync: state.speechLipSync,
                gazeVector: state.mascotGazeVector
            )
            .frame(width: 86, height: 86)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: state.mascotIsOnRightEdge ? .bottomTrailing : .bottomLeading)
        .scaleEffect(state.isMascotPresented ? 1.0 : 0.72, anchor: state.mascotIsOnRightEdge ? .bottomTrailing : .bottomLeading)
        .offset(y: state.isMascotPresented ? 0 : 14)
        .opacity(state.isMascotPresented ? 1.0 : 0.0)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: state.isMascotPresented)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: state.mascotSpeechText)
    }
}
