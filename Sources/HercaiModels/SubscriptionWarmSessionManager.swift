import Foundation
import Network
import HercaiCore

/// Persistent warm-session manager for subscription CLIs (`claude`, `agy`, `codex`).
/// Eliminates per-turn process cold-start latency (~1-2.5s/turn) when "Aboneliklerde Sıcak Oturum" is enabled,
/// while cleanly terminating all background processes when disabled or on app shutdown.
public actor SubscriptionWarmSessionManager {
    public static let shared = SubscriptionWarmSessionManager()

    private var claudeSession: NDJSONWarmCLIProcess?
    private var agySession: NDJSONWarmCLIProcess?
    private var codexServerProcess: Process?
    private var codexServerPort: UInt16 = 47291

    public init() {}

    /// Stops and cleans up every running warm CLI process immediately (0 MB idle RAM when toggled off).
    public func stopAll() {
        claudeSession?.terminate()
        claudeSession = nil
        agySession?.terminate()
        agySession = nil
        if let proc = codexServerProcess {
            if proc.isRunning { proc.terminate() }
            codexServerProcess = nil
        }
    }

    public func stop(providerKey: String) {
        switch providerKey {
        case "claude":
            claudeSession?.terminate()
            claudeSession = nil
        case "agy":
            agySession?.terminate()
            agySession = nil
        case "codex":
            if let proc = codexServerProcess {
                if proc.isRunning { proc.terminate() }
                codexServerProcess = nil
            }
        default:
            break
        }
    }

    // MARK: - Claude CLI Persistent `stream-json` Warm Session

    public func sendClaudeTurn(
        executable: String,
        modelAlias: String?,
        systemPrompt: String,
        userMessage: String,
        timeoutSeconds: Double = 45
    ) async throws -> String {
        let key = "claude|\(modelAlias ?? "default")"
        if let existing = claudeSession, existing.sessionKey == key, existing.isAlive {
            do {
                return try await existing.sendTurn(userMessage: userMessage, timeoutSeconds: timeoutSeconds)
            } catch {
                existing.terminate()
                claudeSession = nil
                throw error
            }
        }

        claudeSession?.terminate()
        var args = [
            "-p",
            "--verbose",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--tools", "",
            "--append-system-prompt", systemPrompt
        ]
        if let modelAlias, !modelAlias.isEmpty {
            args.append(contentsOf: ["--model", modelAlias])
        }

        let session = try NDJSONWarmCLIProcess(
            sessionKey: key,
            executable: executable,
            arguments: args
        )
        claudeSession = session
        do {
            return try await session.sendTurn(userMessage: userMessage, timeoutSeconds: timeoutSeconds)
        } catch {
            session.terminate()
            if claudeSession === session { claudeSession = nil }
            throw error
        }
    }

    // MARK: - Antigravity (`agy`) CLI Persistent `stream-json` Warm Session

    public func sendAgyTurn(
        executable: String,
        modelOverride: String?,
        effort: String,
        systemInstruction: String,
        userMessage: String,
        timeoutSeconds: Double = 45
    ) async throws -> String {
        let key = "agy|\(modelOverride ?? "default")|\(effort)"
        if let existing = agySession, existing.sessionKey == key, existing.isAlive {
            do {
                return try await existing.sendTurn(userMessage: userMessage, timeoutSeconds: timeoutSeconds)
            } catch {
                existing.terminate()
                agySession = nil
                throw error
            }
        }

        agySession?.terminate()
        var args = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--effort", effort
        ]
        if let modelOverride, !modelOverride.isEmpty {
            args.append(contentsOf: ["--model", modelOverride])
        }

        let session = try NDJSONWarmCLIProcess(
            sessionKey: key,
            executable: executable,
            arguments: args
        )
        agySession = session

        let firstTurnPrompt = """
        DO NOT call any tool or shell command. You are strictly a JSON desktop action planner for Hercai on macOS.
        \(systemInstruction)

        \(userMessage)
        """
        do {
            return try await session.sendTurn(userMessage: firstTurnPrompt, timeoutSeconds: timeoutSeconds)
        } catch {
            session.terminate()
            if agySession === session { agySession = nil }
            throw error
        }
    }

    // MARK: - Codex CLI Persistent Local `app-server` Warm Session

    /// Ensures a single local `codex app-server --listen ws://127.0.0.1:<port>` is running
    /// and returns its WebSocket endpoint for `codex exec --remote <url>`.
    public func ensureCodexWarmEndpoint(executable: String) async -> String? {
        let port = codexServerPort
        let endpoint = "ws://127.0.0.1:\(port)"
        if let existing = codexServerProcess, existing.isRunning {
            if await Self.isPortOpen(port: port) {
                return endpoint
            }
            existing.terminate()
            codexServerProcess = nil
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = ["app-server", "--listen", endpoint]
        proc.currentDirectoryURL = FileManager.default.temporaryDirectory
        proc.environment = HercaiPromptBuilder.enrichedEnvironment()
        proc.standardInput = Pipe()
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()

        do {
            try proc.run()
        } catch {
            return nil
        }
        codexServerProcess = proc

        // Wait up to 2.4s for the warm local WebSocket listener to accept connections
        for _ in 0..<40 {
            if !proc.isRunning {
                codexServerProcess = nil
                return nil
            }
            if await Self.isPortOpen(port: port) {
                return endpoint
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
        return proc.isRunning ? endpoint : nil
    }

    private static func isPortOpen(port: UInt16) async -> Bool {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "dev.hercai.warmportcheck")
            let conn = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let settled = WarmFlag()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if settled.trySet() {
                        conn.cancel()
                        continuation.resume(returning: true)
                    }
                case .failed, .cancelled:
                    if settled.trySet() {
                        conn.cancel()
                        continuation.resume(returning: false)
                    }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 0.12) {
                if settled.trySet() {
                    conn.cancel()
                    continuation.resume(returning: false)
                }
            }
        }
    }

    /// Parses one NDJSON line emitted by `claude` or `agy` `--output-format stream-json`.
    /// Returns `(finalResultText, intermediateAssistantText, isTerminalError)`.
    public static func parseStreamJSONLine(_ line: String) -> (finalResult: String?, assistantText: String?, errorMessage: String?) {
        guard let data = line.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = root["type"] as? String else {
            return (nil, nil, nil)
        }

        if type == "result" {
            let isError = (root["is_error"] as? Bool) == true || (root["subtype"] as? String) == "error"
            if isError {
                let err = (root["result"] as? String)
                    ?? (root["error"] as? String)
                    ?? "Warm stream returned an error"
                return (nil, nil, err)
            }
            if let structured = root["structured_output"],
               let sData = try? JSONSerialization.data(withJSONObject: structured),
               let sJSON = String(data: sData, encoding: .utf8),
               !sJSON.isEmpty {
                return (sJSON, nil, nil)
            }
            if let resultText = root["result"] as? String, !resultText.isEmpty {
                return (resultText, nil, nil)
            }
            if let responseText = root["response"] as? String, !responseText.isEmpty {
                return (responseText, nil, nil)
            }
            return ("", nil, nil)
        }

        if type == "assistant" {
            if let msg = root["message"] as? [String: Any] {
                if let content = msg["content"] as? [[String: Any]] {
                    let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
                    if !text.isEmpty { return (nil, text, nil) }
                } else if let text = msg["content"] as? String, !text.isEmpty {
                    return (nil, text, nil)
                }
            }
            if let text = root["text"] as? String, !text.isEmpty {
                return (nil, text, nil)
            }
        }

        return (nil, nil, nil)
    }

    /// Builds a single NDJSON user turn line accepted by both `claude` and `agy` `--input-format stream-json`.
    public static func encodeUserTurnNDJSON(_ content: String) throws -> Data {
        let payload: [String: Any] = [
            "type": "user",
            "message": [
                "role": "user",
                "content": content
            ]
        ]
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A) // newline
        return data
    }
}

/// Manages a single long-lived NDJSON stdin/stdout CLI process (`claude` or `agy`).
private final class NDJSONWarmCLIProcess: @unchecked Sendable {
    let sessionKey: String
    private let process: Process
    private let inPipe = Pipe()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let lineBuffer = LineStreamBuffer()

    var isAlive: Bool {
        process.isRunning && !lineBuffer.isClosed
    }

    init(sessionKey: String, executable: String, arguments: [String]) throws {
        self.sessionKey = sessionKey
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.currentDirectoryURL = FileManager.default.temporaryDirectory
        proc.environment = HercaiPromptBuilder.enrichedEnvironment()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        self.process = proc

        let buf = self.lineBuffer
        outPipe.fileHandleForReading.readabilityHandler = { fh in
            let chunk = fh.availableData
            if chunk.isEmpty {
                fh.readabilityHandler = nil
                buf.finish()
            } else {
                buf.append(chunk)
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { fh in
            let chunk = fh.availableData
            if chunk.isEmpty {
                fh.readabilityHandler = nil
            }
        }
        proc.terminationHandler = { _ in
            buf.finish()
        }
        try proc.run()
    }

    func sendTurn(userMessage: String, timeoutSeconds: Double) async throws -> String {
        guard isAlive else {
            throw NSError(domain: "Hercai.WarmCLI", code: -1, userInfo: [NSLocalizedDescriptionKey: "Warm CLI session closed"])
        }

        let ndjson = try SubscriptionWarmSessionManager.encodeUserTurnNDJSON(userMessage)
        try inPipe.fileHandleForWriting.write(contentsOf: ndjson)

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var latestAssistantText = ""

        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                terminate()
                throw NSError(domain: "Hercai.WarmCLI", code: -2, userInfo: [NSLocalizedDescriptionKey: "Warm CLI turn timed out"])
            }
            guard let line = try await lineBuffer.nextLine(timeout: remaining) else {
                if !latestAssistantText.isEmpty {
                    return latestAssistantText
                }
                throw NSError(domain: "Hercai.WarmCLI", code: -3, userInfo: [NSLocalizedDescriptionKey: "Warm CLI stream ended unexpectedly"])
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let parsed = SubscriptionWarmSessionManager.parseStreamJSONLine(trimmed)
            if let err = parsed.errorMessage {
                throw NSError(domain: "Hercai.WarmCLI", code: -4, userInfo: [NSLocalizedDescriptionKey: err])
            }
            if let assist = parsed.assistantText, !assist.isEmpty {
                latestAssistantText = assist
            }
            if let final = parsed.finalResult {
                return final.isEmpty ? latestAssistantText : final
            }
        }
    }

    func terminate() {
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        try? inPipe.fileHandleForWriting.close()
        lineBuffer.finish()
        if process.isRunning {
            process.terminate()
        }
    }
}

private final class LineStreamBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var rawBuffer = Data()
    private var queuedLines: [String] = []
    private var closed = false
    private var waiter: CheckedContinuation<String?, any Error>?

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    func append(_ data: Data) {
        lock.lock()
        rawBuffer.append(data)
        while let newlineIdx = rawBuffer.firstIndex(of: 0x0A) {
            let lineData = rawBuffer.subdata(in: rawBuffer.startIndex..<newlineIdx)
            rawBuffer.removeSubrange(rawBuffer.startIndex...newlineIdx)
            if let str = String(data: lineData, encoding: .utf8) {
                queuedLines.append(str)
            }
        }
        let deliver: (CheckedContinuation<String?, any Error>, String)?
        if let w = waiter, !queuedLines.isEmpty {
            let line = queuedLines.removeFirst()
            waiter = nil
            deliver = (w, line)
        } else {
            deliver = nil
        }
        lock.unlock()

        if let (w, line) = deliver {
            w.resume(returning: line)
        }
    }

    func finish() {
        lock.lock()
        if !rawBuffer.isEmpty, let str = String(data: rawBuffer, encoding: .utf8) {
            queuedLines.append(str)
            rawBuffer.removeAll()
        }
        closed = true
        let w = waiter
        waiter = nil
        let nextLine = queuedLines.isEmpty ? nil : queuedLines.removeFirst()
        lock.unlock()

        w?.resume(returning: nextLine)
    }

    func nextLine(timeout: TimeInterval) async throws -> String? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String?, any Error>) in
                lock.lock()
                if !queuedLines.isEmpty {
                    let line = queuedLines.removeFirst()
                    lock.unlock()
                    cont.resume(returning: line)
                    return
                }
                if closed {
                    lock.unlock()
                    cont.resume(returning: nil)
                    return
                }
                waiter = cont
                lock.unlock()

                let delay = max(0.05, timeout)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let timedOutWaiter = self.waiter
                    self.waiter = nil
                    self.lock.unlock()
                    timedOutWaiter?.resume(throwing: NSError(
                        domain: "Hercai.WarmCLI",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "Warm CLI read timeout"]
                    ))
                }
            }
        } onCancel: {
            lock.lock()
            let w = waiter
            waiter = nil
            lock.unlock()
            w?.resume(throwing: CancellationError())
        }
    }
}

private final class WarmFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if value { return false }
        value = true
        return true
    }
}
