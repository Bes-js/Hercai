import Foundation
import Speech
import AVFoundation

public enum PCM16WAVEncoder {
    public static func encode(samples: [Float], sampleRate: Int = 16_000) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * 2)
        let chunkSize = 36 + dataSize

        var data = Data()
        data.reserveCapacity(44 + Int(dataSize))
        data.append(contentsOf: "RIFF".utf8)
        data.append(littleEndian: chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.append(littleEndian: UInt32(16))
        data.append(littleEndian: UInt16(1)) // PCM
        data.append(littleEndian: numChannels)
        data.append(littleEndian: UInt32(sampleRate))
        data.append(littleEndian: byteRate)
        data.append(littleEndian: blockAlign)
        data.append(littleEndian: bitsPerSample)
        data.append(contentsOf: "data".utf8)
        data.append(littleEndian: dataSize)

        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let int16 = Int16(clamped * Float(Int16.max))
            data.append(littleEndian: int16)
        }
        return data
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}

/// Bridges downloaded local Qwen3-ASR (MLX) or whisper.cpp models via local CLI runners.
public struct LocalSubprocessASREngine: ASREngineProtocol {
    public let engineName: String
    public let modelDirectory: URL
    public let runtime: ModelRuntime

    public init(engineName: String, modelDirectory: URL, runtime: ModelRuntime) {
        self.engineName = engineName
        self.modelDirectory = modelDirectory
        self.runtime = runtime
    }

    public func transcribe(pcm16kMono: [Float], languageHint: String?) async throws -> ASRResult {
        let started = Date()
        let wavURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hercai-asr-\(UUID().uuidString).wav")
        let wavData = PCM16WAVEncoder.encode(samples: pcm16kMono)
        try wavData.write(to: wavURL)
        defer { try? FileManager.default.removeItem(at: wavURL) }

        let (executable, args) = try resolveCommand(wavURL: wavURL, languageHint: languageHint)
        let output = try await runProcess(executable: executable, arguments: args)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)

        let cleaned = output
            .replacingOccurrences(of: "[BLANK_AUDIO]", with: "")
            .replacingOccurrences(of: "(blank audio)", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ASRResult(
            text: cleaned,
            detectedLanguage: languageHint,
            durationMs: elapsed
        )
    }

    public static func hasWhisperCLI() -> Bool {
        findExecutable(named: ["whisper-cli", "whisper-cpp", "main"]) != nil
    }

    private func resolveCommand(wavURL: URL, languageHint: String?) throws -> (String, [String]) {
        switch runtime {
        case .mlx:
            if let bin = Self.findExecutable(named: ["mlx-qwen3-asr", "qwen3-asr"]) {
                return (bin, ["--model", modelDirectory.path, "--audio", wavURL.path])
            }
            let venvPy = LocalOmniServerManager.venvPythonURL.path
            let pythonExe = FileManager.default.isExecutableFile(atPath: venvPy)
                ? venvPy
                : Self.findExecutable(named: ["python3.13", "python3"])
            if let py = pythonExe {
                let langArg = Self.mlxLanguageName(from: languageHint) ?? ""
                let script = """
                import sys, warnings
                warnings.filterwarnings("ignore")
                try:
                    from mlx_audio.stt import load as load_stt
                except ImportError:
                    from mlx_audio.stt.utils import load_model as load_stt
                model = load_stt(sys.argv[1])
                lang = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else None
                kwargs = {"language": lang} if lang else {}
                try:
                    result = model.generate(sys.argv[2], **kwargs)
                except TypeError:
                    result = model.generate(sys.argv[2])
                text = getattr(result, "text", str(result))
                print(text.strip())
                """
                return (py, ["-c", script, modelDirectory.path, wavURL.path, langArg])
            }
            throw NSError(domain: "Hercai.ASR", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "Qwen3-ASR MLX çalıştırıcısı (`mlx-audio`) kurulu değil. Kurulum Akışı'ndan tek tıkla kurabilirsiniz."
            ])

        case .whisperCpp:
            guard let bin = Self.findExecutable(named: ["whisper-cli", "whisper-cpp", "main"]) else {
                throw NSError(domain: "Hercai.ASR", code: 404, userInfo: [
                    NSLocalizedDescriptionKey: "`whisper-cli` bulunamadı (Homebrew: `brew install whisper-cpp`)."
                ])
            }
            let files = (try? FileManager.default.contentsOfDirectory(at: modelDirectory, includingPropertiesForKeys: nil)) ?? []
            guard let binModel = files.first(where: { $0.pathExtension == "bin" }) else {
                throw NSError(domain: "Hercai.ASR", code: 404, userInfo: [
                    NSLocalizedDescriptionKey: "İndirilmiş .bin whisper modeli bulunamadı."
                ])
            }
            var args = ["-m", binModel.path, "-f", wavURL.path, "--no-timestamps", "-nt"]
            if let lang = Self.whisperLanguageCode(from: languageHint) {
                args.append(contentsOf: ["-l", lang])
            } else {
                args.append(contentsOf: ["-l", "auto"])
            }
            return (bin, args)

        case .appleSpeech, .llamaCpp, .byok, .codexCLI, .claudeCLI, .anthropicAPI:
            throw NSError(domain: "Hercai.ASR", code: 400, userInfo: [
                NSLocalizedDescriptionKey: "Bu runtime ASR için doğrudan desteklenmiyor."
            ])
        }
    }

    private static func whisperLanguageCode(from hint: String?) -> String? {
        guard let hint = hint?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
              !hint.isEmpty, hint != "auto" else { return nil }
        return String(hint.prefix(2))
    }

    private static func mlxLanguageName(from hint: String?) -> String? {
        guard let hint = hint?.lowercased(), !hint.isEmpty, hint != "auto" else { return nil }
        if hint.hasPrefix("tr") { return "Turkish" }
        if hint.hasPrefix("en") { return "English" }
        if hint.hasPrefix("de") { return "German" }
        if hint.hasPrefix("fr") { return "French" }
        if hint.hasPrefix("es") { return "Spanish" }
        if hint.hasPrefix("it") { return "Italian" }
        if hint.hasPrefix("ja") { return "Japanese" }
        if hint.hasPrefix("ko") { return "Korean" }
        if hint.hasPrefix("ru") { return "Russian" }
        if hint.hasPrefix("ar") { return "Arabic" }
        return nil
    }

    private static func findExecutable(named names: [String]) -> String? {
        let searchPaths = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            NSHomeDirectory() + "/.local/bin"
        ]
        for name in names {
            for dir in searchPaths {
                let candidate = "\(dir)/\(name)"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    private func runProcess(executable: String, arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            process.terminationHandler = { proc in
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let outStr = String(data: outData, encoding: .utf8) ?? ""
                let errStr = String(data: errData, encoding: .utf8) ?? ""
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: outStr)
                } else {
                    continuation.resume(throwing: NSError(
                        domain: "Hercai.ASR",
                        code: Int(proc.terminationStatus),
                        userInfo: [NSLocalizedDescriptionKey: errStr.isEmpty ? "ASR işlemi başarısız oldu." : errStr]
                    ))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

/// Built-in macOS Speech framework (`SFSpeechRecognizer`) engine — fast, zero-RAM system transcript option.
public struct AppleSpeechFallbackASREngine: ASREngineProtocol {
    public let engineName: String = "macOS Sistem Speech-to-Text"
    public let localeIdentifier: String
    public let preferOnDevice: Bool

    public init(localeIdentifier: String = "tr-TR", preferOnDevice: Bool = true) {
        self.localeIdentifier = localeIdentifier
        self.preferOnDevice = preferOnDevice
    }

    public func transcribe(pcm16kMono: [Float], languageHint: String?) async throws -> ASRResult {
        let authStatus = await Self.ensureAuthorization()
        guard authStatus == .authorized else {
            throw NSError(domain: "Hercai.ASR", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "macOS Konuşma Tanıma izni verilmedi. Ayarlar → Ses Algılama’dan izin verin."
            ])
        }

        let started = Date()
        let wavURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hercai-apple-asr-\(UUID().uuidString).wav")
        try PCM16WAVEncoder.encode(samples: pcm16kMono).write(to: wavURL)
        defer { try? FileManager.default.removeItem(at: wavURL) }

        let resolvedLocaleID: String = {
            if let hint = languageHint, !hint.isEmpty, hint.lowercased() != "auto" {
                return hint
            }
            if !localeIdentifier.isEmpty, localeIdentifier.lowercased() != "auto" {
                return localeIdentifier
            }
            return Locale.current.identifier
        }()

        let locale = Locale(identifier: resolvedLocaleID)
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else {
            throw NSError(domain: "Hercai.ASR", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "macOS SpeechRecognizer bu dil için kullanılabilir değil (\(locale.identifier))."
            ])
        }

        let request = SFSpeechURLRecognitionRequest(url: wavURL)
        request.requiresOnDeviceRecognition = preferOnDevice && recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = false

        let text: String = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let error {
                    resumed = true
                    continuation.resume(throwing: error)
                } else if let result, result.isFinal {
                    resumed = true
                    continuation.resume(returning: result.bestTranscription.formattedString)
                }
            }
        }

        return ASRResult(
            text: text,
            detectedLanguage: recognizer.locale.identifier,
            durationMs: Int(Date().timeIntervalSince(started) * 1000)
        )
    }

    private static func ensureAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
}
