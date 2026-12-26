import Foundation
import AppKit

/// Direct native macOS automation bridge (zero brittle UI clicking):
/// - Apple Shortcuts (`/usr/bin/shortcuts`)
/// - Apple Mail compose drafts (AppleScript — opens draft safely without auto-sending)
/// - Apple Calendar event creation (AppleScript)
/// - macOS Spotlight instant file search (`/usr/bin/mdfind` + Finder reveal)
public struct MacAutomationBridge: Sendable {
    public init() {}

    /// Lists all installed macOS Shortcuts names.
    public func listShortcuts() async -> [String] {
        let out = await runProcess("/usr/bin/shortcuts", args: ["list"], timeout: 5)
        return out
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Runs an Apple Shortcut by exact name (with optional text input).
    public func runShortcut(name: String, input: String?) async throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Kestirme adı boş." }

        var args = ["run", trimmed]
        var tempURL: URL? = nil
        if let input, !input.isEmpty {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("hercai-shortcut-\(UUID().uuidString).txt")
            try? input.write(to: tmp, atomically: true, encoding: .utf8)
            args.append(contentsOf: ["-i", tmp.path])
            tempURL = tmp
        }
        defer {
            if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
        }

        let output = await runProcess("/usr/bin/shortcuts", args: args, timeout: 25)
        let cleanOut = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanOut.isEmpty ? "Kestirme çalıştırıldı: \(trimmed)" : "Kestirme (\(trimmed)): \(String(cleanOut.prefix(120)))"
    }

    /// Opens a pre-filled Apple Mail compose draft (never sends automatically without user review).
    public func draftMail(to: String, subject: String, body: String) async -> String {
        let escTo = escapeAppleScript(to)
        let escSub = escapeAppleScript(subject)
        let escBody = escapeAppleScript(body)
        let recipientBlock = to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : "make new to recipient at end of to recipients with properties {address:\"\(escTo)\"}"

        let script = """
        tell application "Mail"
            set newMsg to make new outgoing message with properties {subject:"\(escSub)", content:"\(escBody)", visible:true}
            tell newMsg
                \(recipientBlock)
            end tell
            activate
        end tell
        """
        _ = await runProcess("/usr/bin/osascript", args: ["-e", script], timeout: 8)
        return "Mail taslağı açıldı: \(subject.isEmpty ? to : subject)"
    }

    /// Creates a new event in macOS Calendar.app on the default calendar.
    public func createCalendarEvent(title: String, startText: String, durationMinutes: Int) async -> String {
        let escTitle = escapeAppleScript(title)
        let mins = max(15, min(480, durationMinutes))
        let startDate = parseFlexibleDate(startText) ?? Date().addingTimeInterval(3600)
        let endDate = startDate.addingTimeInterval(TimeInterval(mins * 60))

        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: startDate)
        let endComps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: endDate)

        let script = """
        set startDate to current date
        set year of startDate to \(comps.year ?? 2026)
        set month of startDate to \(comps.month ?? 1)
        set day of startDate to \(comps.day ?? 1)
        set hours of startDate to \(comps.hour ?? 10)
        set minutes of startDate to \(comps.minute ?? 0)
        set seconds of startDate to 0

        set endDate to current date
        set year of endDate to \(endComps.year ?? 2026)
        set month of endDate to \(endComps.month ?? 1)
        set day of endDate to \(endComps.day ?? 1)
        set hours of endDate to \(endComps.hour ?? 11)
        set minutes of endDate to \(endComps.minute ?? 0)
        set seconds of endDate to 0

        tell application "Calendar"
            set targetCal to first calendar whose writable is true
            tell targetCal
                make new event at end with properties {summary:"\(escTitle)", start date:startDate, end date:endDate}
            end tell
            activate
        end tell
        """
        _ = await runProcess("/usr/bin/osascript", args: ["-e", script], timeout: 8)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "tr_TR")
        fmt.dateFormat = "d MMM HH:mm"
        return "Takvime eklendi: \(title) (\(fmt.string(from: startDate)))"
    }

    /// Instant macOS Spotlight file search via `mdfind`, optionally revealing top match in Finder.
    public func findFiles(query: String, revealFirst: Bool) async -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Arama terimi boş." }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let out = await runProcess("/usr/bin/mdfind", args: ["-onlyin", home, "-name", trimmed], timeout: 6)
        let paths = out
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains("/Library/Caches/") }

        guard let first = paths.first else {
            return "Spotlight aramasında '\(trimmed)' bulunamadı."
        }

        if revealFirst {
            await MainActor.run {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first)])
            }
        }
        let names = paths.prefix(4).map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
        return "\(paths.count) dosya bulundu: \(names)"
    }

    private func parseFlexibleDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: trimmed) { return d }

        for format in ["yyyy-MM-dd HH:mm", "dd.MM.yyyy HH:mm", "HH:mm"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "tr_TR")
            df.dateFormat = format
            if let d = df.date(from: trimmed) {
                if format == "HH:mm" {
                    let cal = Calendar.current
                    let hm = cal.dateComponents([.hour, .minute], from: d)
                    var today = cal.dateComponents([.year, .month, .day], from: Date())
                    today.hour = hm.hour
                    today.minute = hm.minute
                    return cal.date(from: today)
                }
                return d
            }
        }
        // Handle "yarın 14:00" / "bugün 18:30"
        let lower = trimmed.lowercased(with: Locale(identifier: "tr_TR"))
        if let regex = try? NSRegularExpression(pattern: #"(\d{1,2})[:.](\d{2})"#),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let hrRange = Range(match.range(at: 1), in: lower),
           let minRange = Range(match.range(at: 2), in: lower),
           let hr = Int(lower[hrRange]),
           let mn = Int(lower[minRange]) {
            let base = lower.contains("yarın") ? Date().addingTimeInterval(86400) : Date()
            var comps = Calendar.current.dateComponents([.year, .month, .day], from: base)
            comps.hour = hr
            comps.minute = mn
            return Calendar.current.date(from: comps)
        }
        return nil
    }

    private func escapeAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private func runProcess(_ executable: String, args: [String], timeout: Double) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = args
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = Pipe()
                do {
                    try proc.run()
                    let deadline = Date().addingTimeInterval(timeout)
                    while proc.isRunning && Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.03)
                    }
                    if proc.isRunning { proc.terminate() }
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    continuation.resume(returning: String(data: data, encoding: .utf8) ?? "")
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }
    }
}
