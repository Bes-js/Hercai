import Foundation
import Observation
import HercaiCore

@MainActor
@Observable
public final class ModelHubManager {
    public private(set) var models: [ModelDescriptor] = []
    public private(set) var states: [String: ModelDownloadState] = [:]
    public var selectedASRModelID: String {
        didSet { UserDefaults.standard.set(selectedASRModelID, forKey: Self.selectedASRKey) }
    }
    public var selectedOmniModelID: String {
        didSet { UserDefaults.standard.set(selectedOmniModelID, forKey: Self.selectedOmniKey) }
    }
    public var selectedGroundingModelID: String? {
        didSet { UserDefaults.standard.set(selectedGroundingModelID, forKey: Self.selectedGroundingKey) }
    }
    public var huggingFaceToken: String {
        didSet { UserDefaults.standard.set(huggingFaceToken, forKey: Self.hfTokenKey) }
    }

    public let hardware: HardwareProfile
    public let modelsRootURL: URL

    private let downloader = HuggingFaceDownloader()
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private let customModelsFileURL: URL

    private static let selectedASRKey = "Hercai.selectedASRModelID"
    private static let selectedOmniKey = "Hercai.selectedOmniModelID"
    private static let selectedGroundingKey = "Hercai.selectedGroundingModelID"
    private static let hfTokenKey = "Hercai.huggingFaceToken"

    public init(modelsRootURL: URL? = nil, hardware: HardwareProfile = .current()) {
        self.hardware = hardware
        let baseSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Hercai", isDirectory: true)
        self.modelsRootURL = modelsRootURL ?? baseSupport.appendingPathComponent("Models", isDirectory: true)
        self.customModelsFileURL = baseSupport.appendingPathComponent("custom-models.json")

        let defaultOmniID = HercaiPromptBuilder.findCLI(named: "codex") != nil
            ? "codex-subscription-default"
            : "lfm3-omni-2b-gguf"
        self.selectedASRModelID = UserDefaults.standard.string(forKey: Self.selectedASRKey) ?? "qwen3-asr-0.6b-mlx"
        self.selectedOmniModelID = UserDefaults.standard.string(forKey: Self.selectedOmniKey) ?? defaultOmniID
        self.selectedGroundingModelID = UserDefaults.standard.string(forKey: Self.selectedGroundingKey)
        self.huggingFaceToken = UserDefaults.standard.string(forKey: Self.hfTokenKey) ?? ""

        try? FileManager.default.createDirectory(at: self.modelsRootURL, withIntermediateDirectories: true)
        loadCatalog()
        refreshInstalledStates()
    }

    public var activeASRModel: ModelDescriptor? {
        models.first { $0.id == selectedASRModelID } ?? models.first { $0.role == .asr && $0.isDefault }
    }

    public var activeOmniModel: ModelDescriptor? {
        models.first { $0.id == selectedOmniModelID } ?? models.first { $0.role == .omni && $0.isDefault }
    }

    public func models(for role: ModelRole) -> [ModelDescriptor] {
        models.filter { $0.role == role }
    }

    public func compatibility(for model: ModelDescriptor) -> HardwareCompatibility {
        if !model.runtime.requiresDownload { return .recommended }
        if hardware.totalRAMGB < model.minSystemRAMGB {
            return .insufficientRAM(requiredGB: model.minSystemRAMGB)
        }
        if model.estimatedRAMGB > hardware.safeModelRAMBudgetGB {
            return .tight
        }
        return .recommended
    }

    public func directory(for modelID: String) -> URL {
        modelsRootURL.appendingPathComponent(modelID, isDirectory: true)
    }

    public func loadCatalog() {
        var loaded: [ModelDescriptor] = []
        if let url = Bundle.module.url(forResource: "models-catalog", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let catalog = try? JSONDecoder().decode(ModelCatalogFile.self, from: data) {
            loaded.append(contentsOf: catalog.models)
        }
        if let customData = try? Data(contentsOf: customModelsFileURL),
           let custom = try? JSONDecoder().decode([ModelDescriptor].self, from: customData) {
            loaded.append(contentsOf: custom)
        }
        self.models = loaded
    }

    public func refreshInstalledStates() {
        for model in models {
            if case .downloading = states[model.id] {
                continue
            }
            if !model.runtime.requiresDownload {
                switch model.runtime {
                case .appleSpeech:
                    states[model.id] = .installed(modelsRootURL)
                case .codexCLI:
                    if HercaiPromptBuilder.findCLI(named: "codex") != nil {
                        states[model.id] = .installed(modelsRootURL)
                    } else {
                        states[model.id] = .failed("codex CLI kurulu değil")
                    }
                case .claudeCLI:
                    if HercaiPromptBuilder.findCLI(named: "claude") != nil {
                        states[model.id] = .installed(modelsRootURL)
                    } else {
                        states[model.id] = .failed("claude CLI kurulu değil")
                    }
                case .anthropicAPI, .byok:
                    states[model.id] = .installed(modelsRootURL)
                default:
                    break
                }
                continue
            }
            let dir = directory(for: model.id)
            let marker = dir.appendingPathComponent(".hercai-installed.json")
            if FileManager.default.fileExists(atPath: marker.path) {
                states[model.id] = .installed(dir)
            } else {
                states[model.id] = .notInstalled
            }
        }
    }

    public func download(_ model: ModelDescriptor) {
        guard activeTasks[model.id] == nil else { return }
        let dir = directory(for: model.id)
        let token = huggingFaceToken.isEmpty ? nil : huggingFaceToken
        states[model.id] = .downloading(progress: 0.0, detail: "Başlatılıyor...")

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.downloader.downloadModel(
                    model,
                    to: dir,
                    token: token
                ) { [weak self] progress, detail in
                    Task { @MainActor in
                        self?.states[model.id] = .downloading(progress: progress, detail: detail)
                    }
                }
                self.states[model.id] = .installed(dir)
            } catch is CancellationError {
                self.states[model.id] = .notInstalled
            } catch {
                self.states[model.id] = .failed(error.localizedDescription)
            }
            self.activeTasks[model.id] = nil
        }
        activeTasks[model.id] = task
    }

    public func cancelDownload(for modelID: String) {
        activeTasks[modelID]?.cancel()
        activeTasks[modelID] = nil
        states[modelID] = .notInstalled
    }

    public func deleteModel(_ model: ModelDescriptor) throws {
        cancelDownload(for: model.id)
        let dir = directory(for: model.id)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
        states[model.id] = .notInstalled
    }

    public func addCustomModel(
        name: String,
        role: ModelRole,
        runtime: ModelRuntime,
        huggingFaceRepo: String?,
        endpointURL: String?,
        estimatedRAMGB: Double
    ) {
        let slug = name.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let descriptor = ModelDescriptor(
            id: "custom-\(slug)-\(Int(Date().timeIntervalSince1970))",
            name: name,
            role: role,
            isDefault: false,
            provider: "Kullanıcı",
            license: "Custom",
            runtime: runtime,
            huggingFaceRepo: huggingFaceRepo?.isEmpty == true ? nil : huggingFaceRepo,
            endpointURL: endpointURL?.isEmpty == true ? nil : endpointURL,
            estimatedRAMGB: estimatedRAMGB,
            estimatedDiskGB: estimatedRAMGB,
            minSystemRAMGB: max(8, Int(ceil(estimatedRAMGB))),
            languages: ["multilingual"],
            description: endpointURL != nil ? "Özel API uç noktası: \(endpointURL!)" : "Kullanıcı tarafından eklenen model.",
            isCustom: true
        )
        models.append(descriptor)
        saveCustomModels()
        refreshInstalledStates()
    }

    public func select(_ model: ModelDescriptor) {
        switch model.role {
        case .asr:
            selectedASRModelID = model.id
        case .omni:
            selectedOmniModelID = model.id
        case .grounding:
            selectedGroundingModelID = model.id
        }
    }

    public func downloadRecommendedDefaults() {
        for model in models where model.isDefault {
            if states[model.id]?.isInstalled != true && states[model.id]?.isDownloading != true {
                download(model)
            }
        }
    }

    private func saveCustomModels() {
        let custom = models.filter(\.isCustom)
        if let data = try? JSONEncoder().encode(custom) {
            try? FileManager.default.createDirectory(
                at: customModelsFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: customModelsFileURL, options: .atomic)
        }
    }
}
