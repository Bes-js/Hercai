import Foundation
import HercaiCore

public enum ModelRole: String, Codable, CaseIterable, Sendable {
    case asr
    case omni
    case grounding

    public var displayTitle: String {
        switch self {
        case .asr: return "Ses Algılama (ASR)"
        case .omni: return "Canlı Beyin (Omni / VLM)"
        case .grounding: return "Piksel Grounding (Opsiyonel)"
        }
    }
}

public enum ModelRuntime: String, Codable, CaseIterable, Sendable {
    case appleSpeech
    case mlx
    case llamaCpp
    case whisperCpp
    case codexCLI
    case claudeCLI
    case anthropicAPI
    case byok

    public var displayName: String {
        switch self {
        case .appleSpeech: return "macOS Sistem (Yerleşik)"
        case .mlx: return "Apple MLX (Yerel)"
        case .llamaCpp: return "llama.cpp (Metal)"
        case .whisperCpp: return "whisper.cpp"
        case .codexCLI: return "ChatGPT / Codex Aboneliği"
        case .claudeCLI: return "Claude Aboneliği (CLI)"
        case .anthropicAPI: return "Anthropic Claude API"
        case .byok: return "Bulut / OpenAI-uyumlu API"
        }
    }

    public var isCloudOrSubscription: Bool {
        switch self {
        case .codexCLI, .claudeCLI, .anthropicAPI, .byok: return true
        case .appleSpeech, .mlx, .llamaCpp, .whisperCpp: return false
        }
    }

    public var requiresDownload: Bool {
        switch self {
        case .mlx, .llamaCpp, .whisperCpp: return true
        case .appleSpeech, .codexCLI, .claudeCLI, .anthropicAPI, .byok: return false
        }
    }
}

public struct ModelDescriptor: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let role: ModelRole
    public let isDefault: Bool
    public let provider: String
    public let license: String
    public let runtime: ModelRuntime
    public let huggingFaceRepo: String?
    public let primaryFile: String?
    public let endpointURL: String?
    public let remoteModelID: String?
    public let estimatedRAMGB: Double
    public let estimatedDiskGB: Double
    public let minSystemRAMGB: Int
    public let languages: [String]
    public let description: String
    public let isCustom: Bool

    public init(
        id: String,
        name: String,
        role: ModelRole,
        isDefault: Bool = false,
        provider: String,
        license: String,
        runtime: ModelRuntime,
        huggingFaceRepo: String? = nil,
        primaryFile: String? = nil,
        endpointURL: String? = nil,
        remoteModelID: String? = nil,
        estimatedRAMGB: Double,
        estimatedDiskGB: Double,
        minSystemRAMGB: Int,
        languages: [String],
        description: String,
        isCustom: Bool = false
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.isDefault = isDefault
        self.provider = provider
        self.license = license
        self.runtime = runtime
        self.huggingFaceRepo = huggingFaceRepo
        self.primaryFile = primaryFile
        self.endpointURL = endpointURL
        self.remoteModelID = remoteModelID
        self.estimatedRAMGB = estimatedRAMGB
        self.estimatedDiskGB = estimatedDiskGB
        self.minSystemRAMGB = minSystemRAMGB
        self.languages = languages
        self.description = description
        self.isCustom = isCustom
    }

    enum CodingKeys: String, CodingKey {
        case id, name, role, isDefault, provider, license, runtime
        case huggingFaceRepo, primaryFile, endpointURL, remoteModelID
        case estimatedRAMGB, estimatedDiskGB, minSystemRAMGB
        case languages, description, isCustom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.role = try c.decode(ModelRole.self, forKey: .role)
        self.isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        self.provider = try c.decode(String.self, forKey: .provider)
        self.license = try c.decode(String.self, forKey: .license)
        self.runtime = try c.decode(ModelRuntime.self, forKey: .runtime)
        self.huggingFaceRepo = try c.decodeIfPresent(String.self, forKey: .huggingFaceRepo)
        self.primaryFile = try c.decodeIfPresent(String.self, forKey: .primaryFile)
        self.endpointURL = try c.decodeIfPresent(String.self, forKey: .endpointURL)
        self.remoteModelID = try c.decodeIfPresent(String.self, forKey: .remoteModelID)
        self.estimatedRAMGB = try c.decode(Double.self, forKey: .estimatedRAMGB)
        self.estimatedDiskGB = try c.decode(Double.self, forKey: .estimatedDiskGB)
        self.minSystemRAMGB = try c.decode(Int.self, forKey: .minSystemRAMGB)
        self.languages = try c.decodeIfPresent([String].self, forKey: .languages) ?? []
        self.description = try c.decode(String.self, forKey: .description)
        self.isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }
}

public struct ModelCatalogFile: Codable, Sendable {
    public let schemaVersion: Int
    public let models: [ModelDescriptor]
}

public enum ModelDownloadState: Equatable, Sendable {
    case notInstalled
    case downloading(progress: Double, detail: String)
    case installed(URL)
    case failed(String)

    public var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }

    public var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}

public enum HardwareCompatibility: Equatable, Sendable {
    case recommended
    case tight
    case insufficientRAM(requiredGB: Int)

    public var badgeText: String {
        switch self {
        case .recommended: return "Bu Mac için uygun"
        case .tight: return "RAM sınırında"
        case .insufficientRAM(let gb): return "En az \(gb) GB RAM önerilir"
        }
    }
}
