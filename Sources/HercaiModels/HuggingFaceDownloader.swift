import Foundation
import HercaiCore

public struct HuggingFaceTreeEntry: Decodable, Sendable {
    public let type: String
    public let path: String
    public let size: Int64?
}

public enum ModelDownloadError: LocalizedError, Sendable {
    case missingRepository
    case invalidURL
    case httpStatus(Int, String)
    case noDownloadableFiles
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingRepository:
            return "Bu model için Hugging Face deposu tanımlı değil."
        case .invalidURL:
            return "Geçersiz indirme bağlantısı."
        case .httpStatus(let code, let detail):
            return "İndirme hatası (HTTP \(code)): \(detail)"
        case .noDownloadableFiles:
            return "Depoda indirilebilir ağırlık dosyası bulunamadı."
        case .cancelled:
            return "İndirme iptal edildi."
        }
    }
}

public actor HuggingFaceDownloader {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func downloadModel(
        _ descriptor: ModelDescriptor,
        to destinationDirectory: URL,
        token: String? = nil,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        guard let repo = descriptor.huggingFaceRepo, !repo.isEmpty else {
            throw ModelDownloadError.missingRepository
        }

        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        let filesToDownload: [(path: String, size: Int64)]
        if let primaryFile = descriptor.primaryFile, !primaryFile.isEmpty {
            filesToDownload = [(primaryFile, Int64(descriptor.estimatedDiskGB * 1_000_000_000))]
        } else {
            onProgress(0.01, "Dosya listesi alınıyor (\(repo))...")
            filesToDownload = try await resolveFiles(repo: repo, runtime: descriptor.runtime, token: token)
        }

        guard !filesToDownload.isEmpty else {
            throw ModelDownloadError.noDownloadableFiles
        }

        let totalExpectedBytes = max(1, filesToDownload.reduce(Int64(0)) { $0 + max(1, $1.size) })
        var completedBytes: Int64 = 0

        for (index, item) in filesToDownload.enumerated() {
            try Task.checkCancellation()
            let encodedPath = item.path
                .split(separator: "/")
                .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                .joined(separator: "/")
            guard let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(encodedPath)?download=true") else {
                throw ModelDownloadError.invalidURL
            }

            let targetFile = destinationDirectory.appendingPathComponent(item.path)
            try FileManager.default.createDirectory(
                at: targetFile.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            // Skip already downloaded file of exact size
            if let attrs = try? FileManager.default.attributesOfItem(atPath: targetFile.path),
               let existingSize = attrs[.size] as? Int64,
               item.size > 0,
               existingSize == item.size {
                completedBytes += existingSize
                let pct = min(0.99, Double(completedBytes) / Double(totalExpectedBytes))
                onProgress(pct, "Mevcut dosya atlandı (\(index + 1)/\(filesToDownload.count)): \(item.path)")
                continue
            }

            var request = URLRequest(url: url)
            if let token, !token.isEmpty {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }

            onProgress(
                min(0.99, Double(completedBytes) / Double(totalExpectedBytes)),
                "İndiriliyor (\(index + 1)/\(filesToDownload.count)): \(item.path)"
            )

            let (asyncBytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ModelDownloadError.httpStatus(0, "Geçersiz sunucu yanıtı")
            }
            guard (200...299).contains(http.statusCode) else {
                throw ModelDownloadError.httpStatus(http.statusCode, item.path)
            }

            let tempFile = targetFile.appendingPathExtension("part")
            FileManager.default.createFile(atPath: tempFile.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tempFile)
            defer { try? handle.close() }

            var buffer = Data()
            buffer.reserveCapacity(512 * 1024)
            var fileDownloaded: Int64 = 0
            var lastReportedBytes: Int64 = 0

            for try await byte in asyncBytes {
                try Task.checkCancellation()
                buffer.append(byte)
                fileDownloaded += 1
                if buffer.count >= 256 * 1024 {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    if fileDownloaded - lastReportedBytes >= 1_048_576 {
                        lastReportedBytes = fileDownloaded
                        let overall = Double(completedBytes + fileDownloaded) / Double(totalExpectedBytes)
                        let mb = Double(fileDownloaded) / 1_048_576.0
                        onProgress(
                            min(0.99, overall),
                            String(format: "%@ (%.1f MB)", item.path, mb)
                        )
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
            }
            try handle.close()

            if FileManager.default.fileExists(atPath: targetFile.path) {
                try FileManager.default.removeItem(at: targetFile)
            }
            try FileManager.default.moveItem(at: tempFile, to: targetFile)
            completedBytes += max(fileDownloaded, item.size)
        }

        // Write completion marker
        let marker = destinationDirectory.appendingPathComponent(".hercai-installed.json")
        let meta = try JSONEncoder().encode(descriptor)
        try meta.write(to: marker, options: .atomic)
        onProgress(1.0, "Kurulum tamamlandı")
    }

    private func resolveFiles(
        repo: String,
        runtime: ModelRuntime,
        token: String?
    ) async throws -> [(path: String, size: Int64)] {
        guard let apiURL = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main") else {
            throw ModelDownloadError.invalidURL
        }
        var request = URLRequest(url: apiURL)
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw ModelDownloadError.httpStatus(code, "Depo listesi alınamadı: \(repo)")
        }

        let entries = try JSONDecoder().decode([HuggingFaceTreeEntry].self, from: data)
        let files = entries.filter { $0.type == "file" }

        switch runtime {
        case .llamaCpp:
            // Pick 1 preferred main Q4_K_M GGUF + 1 matching mmproj Q4_K_M GGUF + json configs
            let ggufs = files.filter { $0.path.lowercased().hasSuffix(".gguf") }
            let mainGGUFs = ggufs.filter { !$0.path.lowercased().contains("mmproj") }
            let mmprojGGUFs = ggufs.filter { $0.path.lowercased().contains("mmproj") }

            let preferredMain = mainGGUFs.first { $0.path.lowercased().contains("q4_k_m") }
                ?? mainGGUFs.first { $0.path.lowercased().contains("q4_0") }
                ?? mainGGUFs.first

            let preferredMMProj = mmprojGGUFs.first { $0.path.lowercased().contains("q4_k_m") }
                ?? mmprojGGUFs.first { $0.path.lowercased().contains("q8_0") }
                ?? mmprojGGUFs.first { $0.path.lowercased().contains("f16") }
                ?? mmprojGGUFs.first

            let configs = files.filter { $0.path.lowercased().hasSuffix(".json") }
            var selected: [HuggingFaceTreeEntry] = []
            if let preferredMain { selected.append(preferredMain) }
            if let preferredMMProj { selected.append(preferredMMProj) }
            selected.append(contentsOf: configs)
            return selected.map { ($0.path, $0.size ?? 0) }

        case .mlx, .whisperCpp, .appleSpeech, .byok, .codexCLI, .claudeCLI, .anthropicAPI:
            let allowedExts = [".safetensors", ".json", ".txt", ".tiktoken", ".model", ".bin", ".gguf", ".npz"]
            let filtered = files.filter { entry in
                let lower = entry.path.lowercased()
                if lower.hasPrefix(".") || lower == "readme.md" { return false }
                return allowedExts.contains { lower.hasSuffix($0) }
            }
            return filtered.map { ($0.path, $0.size ?? 0) }
        }
    }
}
