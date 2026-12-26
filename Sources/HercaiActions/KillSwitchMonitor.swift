import Foundation
import AppKit
import CoreGraphics

/// Global <50ms human interrupt monitor using CGEventTap (listen-only) + NSEvent fallback.
/// Pressing Escape anywhere in macOS immediately triggers `onInterrupt`.
@MainActor
public final class KillSwitchMonitor {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var onInterrupt: (() -> Void)?
    private var lastTriggerTime: Date = .distantPast

    public init() {}

    public func start(onInterrupt: @escaping () -> Void) {
        stop()
        self.onInterrupt = onInterrupt
        installMonitors()
    }

    /// Re-attaches CGEventTap if Accessibility permission was granted after launch.
    public func ensureActive() {
        guard onInterrupt != nil else { return }
        if eventTap == nil {
            installCGEventTap()
        } else if let tap = eventTap, !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        if globalMonitor == nil {
            installNSEventMonitors()
        }
    }

    public func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    fileprivate func fireDebounced() {
        let now = Date()
        guard now.timeIntervalSince(lastTriggerTime) > 0.18 else { return }
        lastTriggerTime = now
        onInterrupt?()
    }

    private func installMonitors() {
        installNSEventMonitors()
        installCGEventTap()
    }

    private func installNSEventMonitors() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor in
                    self?.fireDebounced()
                }
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 {
                self?.fireDebounced()
            }
            return event
        }
    }

    private func installCGEventTap() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                let monitor = Unmanaged<KillSwitchMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                Task { @MainActor in
                    monitor.ensureActive()
                }
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown {
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                if keyCode == 53 {
                    let monitor = Unmanaged<KillSwitchMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                    Task { @MainActor in
                        monitor.fireDebounced()
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
    }
}
