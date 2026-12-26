import Foundation
import Observation

public enum LocalServerStatus: Equatable, Sendable {
    case stopped
    case starting
    case running(modelName: String, port: Int)
    case missingRuntime
    case error(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var displayText: String {
        switch self {
        case .stopped: return "Yerel Sunucu: Hazır (Kapalı)"
        case .starting: return "Yerel Sunucu: Başlatılıyor..."
        case .running(let name, let port): return "Yerel Sunucu: Çalışıyor (\(name) · :\(port))"
        case .missingRuntime: return "llama-server kurulu değil"
        case .error(let msg): return "Sunucu Hatası: \(msg)"
        }
    }
}

/// Manages a local `llama-server` (llama.cpp Metal) process for downloaded GGUF models like LFM3-Omni-2B,
/// plus live-streaming Homebrew installation that works reliably inside macOS `.app` bundles.
@MainActor
@Observable
public final class LocalOmniServerManager {
    public private(set) var status: LocalServerStatus = .stopped
    public private(set) var hasLlamaServer: Bool = false
    public private(set) var hasHomebrew: Bool = false
    public private(set) var hasMLXAudio: Bool = false
    public private(set) var isInstallingRuntime: Bool = false
    public private(set) var isInstallingASRRuntime: Bool = false
    public private(set) var installProgress: Double = 0.0
    public private(set) var asrInstallProgress: Double = 0.0
    public private(set) var installLogLines: [String] = []
    public private(set) var latestInstallLine: String = ""
    public private(set) var latestASRInstallLine: String = ""

    nonisolated public static var venvDirectoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Hercai", isDirectory: true)
            .appendingPathComponent("venv", isDirectory: true)
    }

    nonisolated public static var venvPythonURL: URL {
        venvDirectoryURL.appendingPathComponent("bin/python")
    }

    private var serverProcess: Process?
    private let port: Int

    public init(port: Int = 8080) {
        self.port = port
        refreshRuntimeAvailability()
    }

    public func refreshRuntimeAvailability() {
        hasLlamaServer = findLlamaServerBinary() != nil
        hasHomebrew = findHomebrewBinary() != nil
        hasMLXAudio = Self.checkMLXAudioInstalled()
        if !hasLlamaServer && !status.isRunning {
            status = .missingRuntime
        } else if hasLlamaServer && status == .missingRuntime {
            status = .stopped
        }
    }

    public func start(model: ModelDescriptor, modelDirectory: URL) async {
        refreshRuntimeAvailability()
        guard let binary = findLlamaServerBinary() else {
            status = .missingRuntime
            return
        }

        stop()
        status = .starting

        let files = (try? FileManager.default.contentsOfDirectory(at: modelDirectory, includingPropertiesForKeys: nil)) ?? []
        let ggufs = files.filter { $0.pathExtension.lowercased() == "gguf" }
        guard let mainGGUF = ggufs.first(where: { !$0.lastPathComponent.lowercased().contains("mmproj") }) else {
            status = .error("Model klasöründe .gguf dosyası bulunamadı. Model Hub'dan indirin.")
            return
        }
        let mmprojGGUF = ggufs.first(where: { $0.lastPathComponent.lowercased().contains("mmproj") })

        var args = [
            "-m", mainGGUF.path,
            "--host", "127.0.0.1",
            "--port", "\(port)",
            "-ngl", "99",
            "--ctx-size", "4096"
        ]
        if let mmprojGGUF {
            args.append(contentsOf: ["--mmproj", mmprojGGUF.path])
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = args
        process.environment = Self.enrichedEnvironment()
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()

        process.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.serverProcess === proc {
                    self.serverProcess = nil
                    if case .running = self.status {
                        self.status = .stopped
                    } else if case .starting = self.status {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        self.status = .error(errStr.isEmpty ? "llama-server kapandı (kod \(code))." : String(errStr.suffix(200)))
                    }
                }
            }
        }

        do {
            try process.run()
            self.serverProcess = process
        } catch {
            status = .error(error.localizedDescription)
            return
        }

        let healthURL = URL(string: "http://127.0.0.1:\(port)/health")!
        for _ in 0..<50 {
            if serverProcess == nil { return }
            if let (_, resp) = try? await URLSession.shared.data(from: healthURL),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200 {
                status = .running(modelName: model.name, port: port)
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }

        if serverProcess != nil {
            status = .running(modelName: model.name, port: port)
        }
    }

    public func stop() {
        if let proc = serverProcess, proc.isRunning {
            proc.terminate()
        }
        serverProcess = nil
        status = hasLlamaServer ? .stopped : .missingRuntime
    }

    @discardableResult
    public func installLlamaCppViaHomebrew() async -> Bool {
        guard !isInstallingRuntime else { return false }
        refreshRuntimeAvailability()
        guard let brewPath = findHomebrewBinary() else {
            let msg = "Homebrew bulunamadı. Önce brew.sh adresinden Homebrew kurun."
            latestInstallLine = msg
            installLogLines.append(msg)
            status = .error(msg)
            return false
        }

        isInstallingRuntime = true
        installProgress = 0.08
        installLogLines = ["$ brew install llama.cpp"]
        latestInstallLine = "Homebrew başlatılıyor..."
        defer { isInstallingRuntime = false }

        let exitCode: Int32 = await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: brewPath)
            proc.arguments = ["install", "llama.cpp"]
            var env = Self.enrichedEnvironment()
            env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
            env["HOMEBREW_NO_ENV_HINTS"] = "1"
            proc.environment = env

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe

            let handle = pipe.fileHandleForReading
            handle.readabilityHandler = { [weak self] fh in
                let chunk = fh.availableData
                guard !chunk.isEmpty, let text = String(data: chunk, encoding: .utf8) else { return }
                let lines = text
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                guard !lines.isEmpty else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for line in lines {
                        self.latestInstallLine = line
                        self.installLogLines.append(line)
                        if self.installLogLines.count > 80 {
                            self.installLogLines.removeFirst(self.installLogLines.count - 80)
                        }
                        if line.contains("Fetching") { self.installProgress = max(self.installProgress, 0.25) }
                        else if line.contains("Downloading") { self.installProgress = max(self.installProgress, 0.45) }
                        else if line.contains("Pouring") { self.installProgress = max(self.installProgress, 0.78) }
                        else if line.contains("Summary") || line.contains("🍺") { self.installProgress = 0.96 }
                    }
                }
            }

            proc.terminationHandler = { p in
                handle.readabilityHandler = nil
                continuation.resume(returning: p.terminationStatus)
            }

            do {
                try proc.run()
            } catch {
                handle.readabilityHandler = nil
                Task { @MainActor [weak self] in
                    self?.latestInstallLine = error.localizedDescription
                }
                continuation.resume(returning: -1)
            }
        }

        refreshRuntimeAvailability()
        if exitCode == 0 && hasLlamaServer {
            installProgress = 1.0
            latestInstallLine = "llama.cpp (llama-server) başarıyla kuruldu!"
            installLogLines.append("✓ llama-server hazır.")
            status = .stopped
            return true
        } else {
            status = .error("llama.cpp kurulumu tamamlanamadı (kod \(exitCode)).")
            return false
        }
    }

    @discardableResult
    public func installMLXAudioVenv() async -> Bool {
        guard !isInstallingASRRuntime else { return false }
        guard let basePython = findBasePythonBinary() else {
            latestASRInstallLine = "Python 3 bulunamadı (`brew install python@3.13`)."
            return false
        }

        isInstallingASRRuntime = true
        asrInstallProgress = 0.10
        latestASRInstallLine = "İzole Python ortamı (venv) hazırlanıyor..."
        defer { isInstallingASRRuntime = false }

        let venvDir = Self.venvDirectoryURL
        let venvPython = Self.venvPythonURL
        let pipBin = venvDir.appendingPathComponent("bin/pip")

        try? FileManager.default.createDirectory(at: venvDir.deletingLastPathComponent(), withIntermediateDirectories: true)

        if !FileManager.default.isExecutableFile(atPath: venvPython.path) {
            let venvCode = await runSimpleProcess(executable: basePython, arguments: ["-m", "venv", venvDir.path])
            if venvCode != 0 {
                latestASRInstallLine = "Python venv oluşturulamadı (kod \(venvCode))."
                return false
            }
        }

        asrInstallProgress = 0.22
        latestASRInstallLine = "pip güncelleniyor..."
        _ = await runSimpleProcess(executable: pipBin.path, arguments: ["install", "--upgrade", "pip"])

        asrInstallProgress = 0.35
        latestASRInstallLine = "mlx-audio ve bağımlılıkları kuruluyor..."

        let exitCode: Int32 = await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = pipBin
            proc.arguments = ["install", "--upgrade", "mlx-audio"]
            proc.environment = Self.enrichedEnvironment()
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            let handle = pipe.fileHandleForReading
            handle.readabilityHandler = { [weak self] fh in
                let chunk = fh.availableData
                guard !chunk.isEmpty, let text = String(data: chunk, encoding: .utf8) else { return }
                let lines = text.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                guard let last = lines.last else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.latestASRInstallLine = last
                    if last.contains("Downloading") { self.asrInstallProgress = max(self.asrInstallProgress, 0.55) }
                    else if last.contains("Installing collected") { self.asrInstallProgress = max(self.asrInstallProgress, 0.85) }
                }
            }
            proc.terminationHandler = { p in
                handle.readabilityHandler = nil
                continuation.resume(returning: p.terminationStatus)
            }
            do { try proc.run() } catch {
                handle.readabilityHandler = nil
                continuation.resume(returning: -1)
            }
        }

        refreshRuntimeAvailability()
        if exitCode == 0 && hasMLXAudio {
            asrInstallProgress = 1.0
            latestASRInstallLine = "mlx-audio (Qwen3-ASR) başarıyla kuruldu!"
            return true
        } else {
            latestASRInstallLine = "mlx-audio kurulumu tamamlanamadı (kod \(exitCode))."
            return false
        }
    }

    private func runSimpleProcess(executable: String, arguments: [String]) async -> Int32 {
        await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = arguments
            proc.environment = Self.enrichedEnvironment()
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            proc.terminationHandler = { p in continuation.resume(returning: p.terminationStatus) }
            do { try proc.run() } catch { continuation.resume(returning: -1) }
        }
    }

    private func findBasePythonBinary() -> String? {
        let candidates = [
            "/opt/homebrew/bin/python3.13",
            "/opt/homebrew/bin/python3.12",
            "/opt/homebrew/bin/python3.11",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func checkMLXAudioInstalled() -> Bool {
        let venvSite = venvDirectoryURL.appendingPathComponent("lib")
        guard FileManager.default.isExecutableFile(atPath: venvPythonURL.path),
              let pyDirs = try? FileManager.default.contentsOfDirectory(at: venvSite, includingPropertiesForKeys: nil) else {
            return false
        }
        for pyDir in pyDirs {
            let pkg = pyDir.appendingPathComponent("site-packages/mlx_audio")
            if FileManager.default.fileExists(atPath: pkg.path) {
                return true
            }
        }
        return false
    }

    private func findLlamaServerBinary() -> String? {
        let paths = [
            "/opt/homebrew/bin/llama-server",
            "/usr/local/bin/llama-server",
            NSHomeDirectory() + "/.local/bin/llama-server"
        ]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func findHomebrewBinary() -> String? {
        let paths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func enrichedEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(extra):\(existing)"
        } else {
            env["PATH"] = extra
        }
        return env
    }
}
