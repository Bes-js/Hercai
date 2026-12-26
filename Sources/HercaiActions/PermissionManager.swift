import Foundation
import AppKit
import AVFoundation
import Speech
import ApplicationServices
import CoreGraphics
import Observation

public struct PermissionStatus: Equatable, Sendable {
    public let accessibility: Bool
    public let screenRecording: Bool
    public let microphone: Bool
    public let speechRecognition: Bool

    public var allGranted: Bool {
        accessibility && screenRecording && microphone
    }
}

@MainActor
@Observable
public final class PermissionManager {
    public private(set) var status = PermissionStatus(
        accessibility: false,
        screenRecording: false,
        microphone: false,
        speechRecognition: false
    )

    public init() {
        refresh()
    }

    public func refresh() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let ax = AXIsProcessTrustedWithOptions([promptKey: false] as CFDictionary)
        let screen = CGPreflightScreenCaptureAccess()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let speech = SFSpeechRecognizer.authorizationStatus() == .authorized
        status = PermissionStatus(
            accessibility: ax,
            screenRecording: screen,
            microphone: mic,
            speechRecognition: speech
        )
    }

    public func requestSpeechRecognition() async {
        _ = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        refresh()
    }

    public func requestAccessibilityPrompt() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPrivacyPane("Privacy_Accessibility")
    }

    /// Clears stale macOS TCC Accessibility entries bound to an older ad-hoc build CDHash,
    /// then re-prompts so toggling Hercai ON binds cleanly to the currently running binary.
    public func resetAndRequestAccessibility() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.Bes-js.Hercai"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        proc.arguments = ["reset", "Accessibility", bundleID]
        try? proc.run()
        proc.waitUntilExit()

        refresh()
        requestAccessibilityPrompt()
    }

    public func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        openPrivacyPane("Privacy_ScreenCapture")
    }

    public func requestMicrophone() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
    }

    public func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
