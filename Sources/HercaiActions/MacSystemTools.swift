import Foundation

public enum MacSystemToolError: LocalizedError, Sendable {
    case unsupportedCommand(String)
    case scriptFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedCommand(let cmd):
            return "Bilinmeyen sistem komutu: \(cmd)"
        case .scriptFailed(let detail):
            return "macOS araç hatası: \(detail)"
        }
    }
}

/// Native macOS system & Apple app tools (Zero-UI, deterministic, instant execution via AppleScript/JXA).
/// Handles system volume, media playback, Dark Mode, Apple Notes, and Apple Reminders directly without clicking pixels.
public struct MacSystemTools: Sendable {
    public init() {}

    public func executeSystemControl(command rawCommand: String, value: Int?) async throws -> String {
        let cmd = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch cmd {
        case "volume_up", "ses_artir", "sesi_ac":
            let step = max(5, min(50, value ?? 15))
            let script = """
            set curVol to output volume of (get volume settings)
            set nextVol to curVol + \(step)
            if nextVol > 100 then set nextVol to 100
            set volume output muted false
            set volume output volume nextVol
            return nextVol
            """
            let res = try await runAppleScript(script)
            return "Ses artırıldı (%\(res.isEmpty ? "\(step)" : res))"

        case "volume_down", "ses_kis", "sesi_kis":
            let step = max(5, min(50, value ?? 15))
            let script = """
            set curVol to output volume of (get volume settings)
            set nextVol to curVol - \(step)
            if nextVol < 0 then set nextVol to 0
            set volume output volume nextVol
            return nextVol
            """
            let res = try await runAppleScript(script)
            return "Ses kısıldı (%\(res.isEmpty ? "\(step)" : res))"

        case "volume_set", "ses_ayarla":
            let level = max(0, min(100, value ?? 50))
            _ = try await runAppleScript("set volume output muted false\nset volume output volume \(level)")
            return "Ses seviyesi %\(level) yapıldı"

        case "mute", "sessiz", "sesi_kapat":
            _ = try await runAppleScript("set volume output muted true")
            return "Ses kapatıldı (sessiz)"

        case "unmute", "sesi_geri_ac":
            _ = try await runAppleScript("set volume output muted false")
            return "Ses tekrar açıldı"

        case "dark_mode_toggle", "dark_mode", "karanlik_mod":
            let script = """
            tell application "System Events"
                tell appearance preferences
                    set dark mode to not dark mode
                    return dark mode
                end tell
            end tell
            """
            let res = try await runAppleScript(script)
            return res.lowercased() == "true" ? "Karanlık mod açıldı" : "Aydınlık mod açıldı"

        case "dark_mode_on":
            _ = try await runAppleScript("""
            tell application "System Events"
                tell appearance preferences to set dark mode to true
            end tell
            """)
            return "Karanlık mod açıldı"

        case "dark_mode_off":
            _ = try await runAppleScript("""
            tell application "System Events"
                tell appearance preferences to set dark mode to false
            end tell
            """)
            return "Aydınlık mod açıldı"

        case "media_play_pause", "play_pause", "muzik_duraklat":
            return try await controlMedia(action: "playpause")

        case "media_next", "next_track", "sonraki_sarki":
            return try await controlMedia(action: "next")

        case "media_prev", "previous_track", "onceki_sarki":
            return try await controlMedia(action: "previous")

        default:
            throw MacSystemToolError.unsupportedCommand(rawCommand)
        }
    }

    public func createNote(title rawTitle: String, body rawBody: String) async throws -> String {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTitle = Self.escapeAppleScript(title.isEmpty ? "Hercai Notu" : title)
        let htmlBody = Self.escapeAppleScript(
            "<h1>\(Self.escapeHTML(title.isEmpty ? "Hercai Notu" : title))</h1><p>\(Self.escapeHTML(body).replacingOccurrences(of: "\n", with: "<br>"))</p>"
        )

        let script = """
        tell application "Notes"
            activate
            set defaultAcc to first account
            make new note at defaultAcc with properties {name:"\(safeTitle)", body:"\(htmlBody)"}
        end tell
        """
        _ = try await runAppleScript(script, timeoutMs: 4000)
        return "Notlar'da oluşturuldu: \(title.isEmpty ? "Hercai Notu" : title)"
    }

    public func createReminder(title rawTitle: String, due: String?) async throws -> String {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw MacSystemToolError.scriptFailed("Anımsatıcı başlığı boş olamaz.")
        }
        let safeTitle = Self.escapeAppleScript(title)
        let dueNote = due?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let safeBody = Self.escapeAppleScript(dueNote.isEmpty ? "" : "Zaman: \(dueNote)")

        let script = """
        tell application "Reminders"
            set targetList to default list
            make new reminder at end of reminders of targetList with properties {name:"\(safeTitle)", body:"\(safeBody)"}
        end tell
        """
        _ = try await runAppleScript(script, timeoutMs: 4000)
        return dueNote.isEmpty ? "Anımsatıcı eklendi: \(title)" : "Anımsatıcı eklendi: \(title) (\(dueNote))"
    }

    private func controlMedia(action: String) async throws -> String {
        let script: String
        let label: String
        switch action {
        case "next":
            label = "Sonraki parçaya geçildi"
            script = """
            if application "Spotify" is running then
                tell application "Spotify" to next track
            else if application "Music" is running then
                tell application "Music" to next track
            else
                tell application "System Events" to key code 16
            end if
            """
        case "previous":
            label = "Önceki parçaya dönüldü"
            script = """
            if application "Spotify" is running then
                tell application "Spotify" to previous track
            else if application "Music" is running then
                tell application "Music" to previous track
            else
                tell application "System Events" to key code 17
            end if
            """
        default:
            label = "Medya oynat/duraklat değiştirildi"
            script = """
            if application "Spotify" is running then
                tell application "Spotify" to playpause
            else if application "Music" is running then
                tell application "Music" to playpause
            else
                tell application "System Events" to key code 49
            end if
            """
        }
        _ = try await runAppleScript(script, timeoutMs: 2500)
        return label
    }

    private static func escapeAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func runAppleScript(_ source: String, timeoutMs: Int = 3000) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", source]
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let gate = ToolContinuationGate()
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + .milliseconds(timeoutMs))
            timer.setEventHandler {
                if gate.tryEnter() {
                    if proc.isRunning { proc.terminate() }
                    continuation.resume(throwing: MacSystemToolError.scriptFailed("Zaman aşımı (\(timeoutMs) ms)"))
                }
            }
            timer.resume()

            proc.terminationHandler = { p in
                timer.cancel()
                guard gate.tryEnter() else { return }
                let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if p.terminationStatus == 0 {
                    continuation.resume(returning: out)
                } else {
                    continuation.resume(throwing: MacSystemToolError.scriptFailed(err.isEmpty ? "Kod \(p.terminationStatus)" : err))
                }
            }

            do {
                try proc.run()
            } catch {
                timer.cancel()
                if gate.tryEnter() {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

private final class ToolContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false

    func tryEnter() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if entered { return false }
        entered = true
        return true
    }
}
