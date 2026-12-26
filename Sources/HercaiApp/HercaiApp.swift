import SwiftUI
import AppKit
import Carbon.HIToolbox
import HercaiCore

/// Native macOS multi-hotkey registration via Carbon `RegisterEventHotKey`.
/// Works reliably from any app, space, or monitor without Input Monitoring issues
/// and cleanly swallows keystrokes so the frontmost app does not receive them.
@MainActor
private final class GlobalHotkeyRegistrar {
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandlerRef: EventHandlerRef?
    private var handlers: [UInt32: () -> Void] = [:]
    private var shouldIgnore: (() -> Bool)?

    func register(
        shouldIgnore: @escaping () -> Bool,
        bindings: [(id: UInt32, combo: KeyCombo, handler: () -> Void)]
    ) {
        unregister()
        self.shouldIgnore = shouldIgnore

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userData = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData in
                guard let userData, let eventRef else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else {
                    return OSStatus(eventNotHandledErr)
                }
                let id = hotKeyID.id
                let registrar = Unmanaged<GlobalHotkeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    guard registrar.shouldIgnore?() != true else { return }
                    registrar.handlers[id]?()
                }
                return noErr
            },
            1,
            &eventSpec,
            userData,
            &eventHandlerRef
        )

        guard installStatus == noErr else { return }

        for binding in bindings {
            handlers[binding.id] = binding.handler
            let hotKeyID = EventHotKeyID(signature: OSType(0x48524349), id: binding.id) // 'HRCI'
            var ref: EventHotKeyRef?
            let regStatus = RegisterEventHotKey(
                binding.combo.keyCode,
                binding.combo.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if regStatus == noErr, let ref {
                hotKeyRefs.append(ref)
            }
        }
    }

    func unregister() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        handlers.removeAll()
        shouldIgnore = nil
    }
}

/// Reliable system-wide Push-to-Talk modifier hold monitor built on `CGEventTap`
/// (supports customizable Option ⌥ / Control ⌃ / Right ⌘ / Shift ⇧) with a 220ms hold guard so
/// normal typing combos never accidentally trigger voice capture.
@MainActor
private final class OptionPushToTalkMonitor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var localFlagsMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalFlagsFallback: Any?

    private var isModifierHeld = false
    private var isDictationActive = false
    private var holdTimerTask: Task<Void, Never>?

    private var isEnabled: (() -> Bool)?
    private var modifierProvider: (() -> PushToTalkModifier)?
    private var onBegin: (() -> Void)?
    private var onEnd: (() -> Void)?

    func start(
        isEnabled: @escaping () -> Bool,
        modifierProvider: @escaping () -> PushToTalkModifier,
        onBegin: @escaping () -> Void,
        onEnd: @escaping () -> Void
    ) {
        stop()
        self.isEnabled = isEnabled
        self.modifierProvider = modifierProvider
        self.onBegin = onBegin
        self.onEnd = onEnd

        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<OptionPushToTalkMonitor>.fromOpaque(refcon).takeUnretainedValue()
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let flags = event.flags
                if type == .flagsChanged {
                    let hasOpt = flags.contains(.maskAlternate)
                    let hasCtrl = flags.contains(.maskControl)
                    let hasCmd = flags.contains(.maskCommand)
                    let hasShift = flags.contains(.maskShift)
                    Task { @MainActor in
                        monitor.handleFlagsChanged(
                            keyCode: keyCode,
                            hasOption: hasOpt,
                            hasControl: hasCtrl,
                            hasCommand: hasCmd,
                            hasShift: hasShift
                        )
                    }
                } else if type == .keyDown {
                    Task { @MainActor in
                        monitor.handleOtherKeyPressed()
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: userInfo
        ) {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            self.eventTap = tap
            self.runLoopSource = source
        } else {
            globalFlagsFallback = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                let mods = event.modifierFlags
                let code = Int64(event.keyCode)
                Task { @MainActor [weak self] in
                    self?.handleFlagsChanged(
                        keyCode: code,
                        hasOption: mods.contains(.option),
                        hasControl: mods.contains(.control),
                        hasCommand: mods.contains(.command),
                        hasShift: mods.contains(.shift)
                    )
                }
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let mods = event.modifierFlags
            self?.handleFlagsChanged(
                keyCode: Int64(event.keyCode),
                hasOption: mods.contains(.option),
                hasControl: mods.contains(.control),
                hasCommand: mods.contains(.command),
                hasShift: mods.contains(.shift)
            )
            return event
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleOtherKeyPressed()
            return event
        }
    }

    func stop() {
        holdTimerTask?.cancel()
        holdTimerTask = nil
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
        if let m = globalFlagsFallback { NSEvent.removeMonitor(m); globalFlagsFallback = nil }
        if let m = localFlagsMonitor { NSEvent.removeMonitor(m); localFlagsMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        isModifierHeld = false
        isDictationActive = false
    }

    private func handleFlagsChanged(
        keyCode: Int64,
        hasOption: Bool,
        hasControl: Bool,
        hasCommand: Bool,
        hasShift: Bool
    ) {
        let targetMod = modifierProvider?() ?? .option
        let isTargetKey = targetMod.keyCodes.contains(keyCode)
        guard isTargetKey || isModifierHeld else { return }

        let targetDown: Bool
        let otherMods: Bool
        switch targetMod {
        case .option:
            targetDown = hasOption
            otherMods = hasCommand || hasControl || hasShift
        case .control:
            targetDown = hasControl
            otherMods = hasCommand || hasOption || hasShift
        case .rightCommand:
            targetDown = hasCommand
            otherMods = hasOption || hasControl || hasShift
        case .shift:
            targetDown = hasShift
            otherMods = hasCommand || hasControl || hasOption
        }

        if otherMods {
            cancelPendingHold()
            return
        }

        if targetDown && !isModifierHeld {
            guard isEnabled?() == true else { return }
            isModifierHeld = true
            holdTimerTask?.cancel()
            holdTimerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, self.isModifierHeld, !self.isDictationActive else { return }
                self.isDictationActive = true
                self.onBegin?()
            }
        } else if !targetDown && isModifierHeld {
            isModifierHeld = false
            holdTimerTask?.cancel()
            holdTimerTask = nil
            if isDictationActive {
                isDictationActive = false
                onEnd?()
            }
        }
    }

    private func handleOtherKeyPressed() {
        // User pressed a shortcut combo like Option+Q (@) — cancel pending dictation hold
        cancelPendingHold()
    }

    private func cancelPendingHold() {
        holdTimerTask?.cancel()
        holdTimerTask = nil
    }
}

/// Borderless keyable floating panel hosting Hercai's `rounded-xl` (20pt) popover bubble.
private final class KeyablePopoverPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Pure macOS Menu Bar / Dynamic Island Tray App with ZERO standalone desktop windows.
/// Uses a custom transparent `KeyablePopoverPanel` so the outer box renders true `rounded-xl` (20pt)
/// continuous corners, a pixel-accurate top arrow, and silky `0.28s` grow/shrink animations.
@MainActor
final class StatusBarPopoverController: NSObject {
    private let statusItem: NSStatusItem
    private let panel: KeyablePopoverPanel
    private let onboardingWizard: OnboardingWizardWindowController
    private let settingsWindow: HercaiSettingsWindowController
    private let controller: AppController
    private let router = TrayRouter()
    private let globalHotkey = GlobalHotkeyRegistrar()
    private let pushToTalkMonitor = OptionPushToTalkMonitor()
    private var outsideClickMonitor: Any?
    private var localHotkeyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var pinnedTopY: CGFloat = 0
    private var currentPanelSize: NSSize = NSSize(width: TrayRoute.uniformWidth, height: 230)

    private var isPopoverShown: Bool {
        panel.isVisible
    }

    init(controller: AppController) {
        self.controller = controller
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.panel = KeyablePopoverPanel(
            contentRect: NSRect(x: 0, y: 0, width: TrayRoute.uniformWidth, height: 230),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.onboardingWizard = OnboardingWizardWindowController(controller: controller)
        self.settingsWindow = HercaiSettingsWindowController(controller: controller)
        super.init()

        configureStatusButton()
        configurePanel()
        installHotkeys()
        wirePresentationMode()

        controller.onOpenOnboardingWizard = { [weak self] in
            self?.closePopover()
            self?.onboardingWizard.show()
        }

        // Animated 5-step First-Launch Setup Wizard
        if controller.shouldAutoPresentOnboarding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.onboardingWizard.show()
            }
        }
    }

    private func wirePresentationMode() {
        applyPresentationMode(controller.presentationMode)
        controller.onPresentationModeChanged = { [weak self] mode in
            self?.applyPresentationMode(mode)
        }
        controller.overlay.onGearButtonClicked = { [weak self] anchorView in
            self?.togglePopover(relativeTo: anchorView)
        }
    }

    private func applyPresentationMode(_ mode: HercaiPresentationMode) {
        if isPopoverShown {
            closePopover()
        }
        statusItem.isVisible = (mode == .trayMenu)
        controller.overlay.syncPresentationMode(mode)
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        if let trayImg = HercaiBrandAssets.trayMark {
            trayImg.size = NSSize(width: 18, height: 18)
            trayImg.isTemplate = false
            button.image = trayImg
            button.imagePosition = .imageOnly
        } else {
            button.image = NSImage(systemSymbolName: "cursorarrow.motionlines", accessibilityDescription: "Hercai")
        }
        button.toolTip = "Hercai"
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func initialSize(for route: TrayRoute) -> NSSize {
        route.preferredSize(
            missingPermissions: !controller.permissions.status.allGranted,
            isBusy: controller.agentState.isBusy
        )
    }

    private func configurePanel() {
        let startSize = initialSize(for: .home)
        currentPanelSize = startSize
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.acceptsMouseMovedEvents = true
        panel.level = .popUpMenu
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isMovable = false

        let rootView = TrayPopoverView(
            controller: controller,
            router: router,
            onOpenAskBar: { [weak self] in
                self?.controller.overlay.toggleAskBar()
            },
            onOpenSettings: { [weak self] tab in
                guard let self else { return }
                self.closePopover()
                DispatchQueue.main.async { [weak self] in
                    self?.settingsWindow.show(tab: tab)
                }
            },
            onDismiss: { [weak self] in
                self?.closePopover()
            },
            onRouteSizeChanged: { [weak self] newSize in
                guard let self else { return }
                self.resizePanel(to: newSize, animated: self.isPopoverShown)
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentViewController = hosting

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.isPopoverShown == true {
                    self?.closePopover()
                }
            }
        }
    }

    private func resizePanel(to newSize: NSSize, animated: Bool) {
        guard abs(currentPanelSize.width - newSize.width) > 0.5 ||
              abs(currentPanelSize.height - newSize.height) > 0.5 else { return }
        currentPanelSize = newSize
        let currentFrame = panel.frame
        let topY = pinnedTopY > 0 ? pinnedTopY : currentFrame.maxY
        let targetFrame = NSRect(
            x: currentFrame.minX,
            y: topY - newSize.height,
            width: newSize.width,
            height: newSize.height
        )
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func registerGlobalHotkeys() {
        let s = controller.shortcutSettings
        globalHotkey.register(
            shouldIgnore: { [weak self] in
                self?.controller.isRecordingShortcut == true
            },
            bindings: [
                (id: 1, combo: s.askHercai, handler: { [weak self] in
                    guard let self else { return }
                    if self.isPopoverShown { self.closePopover() }
                    self.controller.overlay.toggleAskBar()
                }),
                (id: 2, combo: s.toggleListening, handler: { [weak self] in
                    guard let self else { return }
                    if self.isPopoverShown { self.closePopover() }
                    self.controller.toggleVoiceListening()
                })
            ]
        )
    }

    private func installHotkeys() {
        registerGlobalHotkeys()
        controller.onShortcutsChanged = { [weak self] _ in
            self?.registerGlobalHotkeys()
        }

        // Local shortcuts when Tray Popover or Dynamic Island Ask Bar has focus
        localHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.controller.isRecordingShortcut {
                return event
            }
            let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])
            let hasCtrl = mods.contains(.control)
            let hasOpt = mods.contains(.option)
            let hasShift = mods.contains(.shift)
            let hasCmd = mods.contains(.command)
            let s = self.controller.shortcutSettings

            if s.askHercai.matches(keyCode: event.keyCode, control: hasCtrl, option: hasOpt, shift: hasShift, command: hasCmd) {
                if self.isPopoverShown { self.closePopover() }
                self.controller.overlay.toggleAskBar()
                return nil
            }

            if s.toggleListening.matches(keyCode: event.keyCode, control: hasCtrl, option: hasOpt, shift: hasShift, command: hasCmd) {
                if self.isPopoverShown { self.closePopover() }
                self.controller.toggleVoiceListening()
                return nil
            }

            if s.openSettings.matches(keyCode: event.keyCode, control: hasCtrl, option: hasOpt, shift: hasShift, command: hasCmd) {
                if self.isPopoverShown { self.closePopover() }
                self.settingsWindow.show(tab: .general)
                return nil
            }

            if event.keyCode == 12 && mods == .command {
                self.controller.shutdown()
                NSApp.terminate(nil)
                return nil
            }

            if s.emergencyStop.matches(keyCode: event.keyCode, control: hasCtrl, option: hasOpt, shift: hasShift, command: hasCmd) {
                if self.settingsWindow.isVisible {
                    self.settingsWindow.dismiss()
                    return nil
                }
                if self.onboardingWizard.isVisible {
                    self.onboardingWizard.dismiss()
                    return nil
                }
                if self.controller.overlay.state.isAskBarOpen {
                    self.controller.overlay.toggleAskBar()
                    return nil
                }
                if self.controller.agentState.isBusy {
                    self.controller.emergencyStop(reason: "ESC ile durduruldu")
                    return nil
                }
                if self.isPopoverShown {
                    if self.router.route != .home {
                        self.router.pop(to: .home)
                    } else {
                        self.closePopover()
                    }
                    return nil
                }
            }

            return event
        }
        // Reliable CGEventTap Push-to-Talk monitor honoring user's chosen modifier key
        pushToTalkMonitor.start(
            isEnabled: { [weak self] in
                guard let self else { return false }
                return self.controller.enablePushToTalkDictation && !self.controller.isRecordingShortcut
            },
            modifierProvider: { [weak self] in
                self?.controller.shortcutSettings.pushToTalkModifier ?? .option
            },
            onBegin: { [weak self] in
                self?.controller.beginPushToTalkDictation()
            },
            onEnd: { [weak self] in
                self?.controller.endPushToTalkDictation()
            }
        )
    }

    @objc func togglePopover(_ sender: AnyObject?) {
        if isPopoverShown {
            closePopover()
        } else {
            showPopover(at: .home)
        }
    }

    func togglePopover(relativeTo anchorView: NSView) {
        if isPopoverShown {
            closePopover()
        } else {
            showPopover(at: .home, relativeTo: anchorView)
        }
    }

    func showPopover(at route: TrayRoute = .home, relativeTo customAnchor: NSView? = nil) {
        let anchorView: NSView? = {
            if let customAnchor, customAnchor.window != nil {
                return customAnchor
            }
            if controller.presentationMode == .dynamicIsland,
               let gearAnchor = controller.overlay.gearAnchorView,
               gearAnchor.window != nil {
                return gearAnchor
            }
            return statusItem.button
        }()
        guard let anchor = anchorView, let anchorWindow = anchor.window else { return }

        controller.permissions.refresh()
        router.route = route
        let size = initialSize(for: route)
        currentPanelSize = size

        let rectInWindow = anchor.convert(anchor.bounds, to: nil)
        let rectOnScreen = anchorWindow.convertToScreen(rectInWindow)
        let screenFrame = anchorWindow.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let desiredCenterX = rectOnScreen.midX
        let panelX = min(
            max(screenFrame.minX + 8, desiredCenterX - size.width * 0.5),
            screenFrame.maxX - size.width - 8
        )
        let topY = rectOnScreen.minY - 3
        pinnedTopY = topY
        router.arrowCenterX = desiredCenterX - panelX

        let finalFrame = NSRect(x: panelX, y: topY - size.height, width: size.width, height: size.height)
        panel.alphaValue = 0
        panel.setFrame(finalFrame, display: true)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().alphaValue = 1
        }

        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    if self?.isPopoverShown == true {
                        self?.closePopover()
                    }
                }
            }
        }
    }

    func closePopover() {
        removeOutsideClickMonitor()
        PointerCursorCoordinator.shared.resetAll()
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        router.route = .home
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }
}

@MainActor
final class HercaiAppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController()
    private var statusBarController: StatusBarPopoverController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMinimalEditMenu()
        statusBarController = StatusBarPopoverController(controller: controller)
    }

    /// Accessory apps without a desktop WindowGroup lack a default Edit menu, which breaks Cmd+C/V/X/A in TextFields.
    private func installMinimalEditMenu() {
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
    }
}

@main
struct HercaiApp: App {
    @NSApplicationDelegateAdaptor(HercaiAppDelegate.self) private var appDelegate

    var body: some Scene {
        // Pure tray-only app — zero desktop windows!
        Settings {
            EmptyView()
        }
    }
}
