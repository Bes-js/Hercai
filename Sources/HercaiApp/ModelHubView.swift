import SwiftUI
import HercaiCore
import HercaiModels

enum ModelHubFilter: String, CaseIterable, Identifiable {
    case subscriptions = "Abonelik & Bulut"
    case localOmni = "Yerel Modeller"
    case asr = "Ses (ASR)"
    case grounding = "Grounding"

    var id: String { rawValue }
}

struct ModelHubView: View {
    let controller: AppController
    private var hub: ModelHubManager { controller.modelHub }

    @State private var selectedFilter: ModelHubFilter = .subscriptions
    @State private var searchText = ""
    @State private var showingAddCustom = false

    private let columns = [
        GridItem(.adaptive(minimum: 270, maximum: 420), spacing: 12)
    ]

    private var filteredModels: [ModelDescriptor] {
        let base: [ModelDescriptor] = {
            switch selectedFilter {
            case .subscriptions:
                return hub.models.filter { $0.role == .omni && $0.runtime.isCloudOrSubscription }
            case .localOmni:
                return hub.models.filter { $0.role == .omni && !$0.runtime.isCloudOrSubscription }
            case .asr:
                return hub.models(for: .asr)
            case .grounding:
                return hub.models(for: .grounding)
            }
        }()

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.name.lowercased().contains(q) ||
            $0.provider.lowercased().contains(q) ||
            $0.runtime.displayName.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 12) {
                Text("Modeller")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(HercaiTheme.textPrimary)

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(HercaiTheme.textMuted)
                    TextField("Ara...", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .frame(width: 160)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(HercaiTheme.card))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(HercaiTheme.hairBorder, lineWidth: 1))

                Button {
                    showingAddCustom = true
                } label: {
                    Label("Ekle", systemImage: "plus")
                }
                .buttonStyle(HercaiSecondaryButton())
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 14)

            // Segmented Pill Tabs
            HStack(spacing: 6) {
                ForEach(ModelHubFilter.allCases) { filter in
                    let active = selectedFilter == filter
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { selectedFilter = filter }
                    } label: {
                        Text(filter.rawValue)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(active ? HercaiTheme.red : HercaiTheme.card)
                            )
                            .overlay(
                                Capsule().stroke(active ? Color.clear : HercaiTheme.hairBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("\(hub.hardware.chipName) · \(hub.hardware.totalRAMGB) GB")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HercaiTheme.textMuted)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)

            // 2-Column Modern Card Grid
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(filteredModels) { model in
                        ModernModelCard(controller: controller, model: model)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .background(HercaiTheme.canvas)
        .sheet(isPresented: $showingAddCustom) {
            AddCustomModelSheet(hub: hub)
        }
    }
}

private struct ModernModelCard: View {
    let controller: AppController
    let model: ModelDescriptor
    private var hub: ModelHubManager { controller.modelHub }

    private var state: ModelDownloadState {
        hub.states[model.id] ?? .notInstalled
    }

    private var isSelected: Bool {
        switch model.role {
        case .asr: return hub.selectedASRModelID == model.id
        case .omni: return hub.selectedOmniModelID == model.id
        case .grounding: return hub.selectedGroundingModelID == model.id
        }
    }

    private var compat: HardwareCompatibility {
        hub.compatibility(for: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Eyebrow + Active dot
            HStack {
                Text(model.provider.uppercased())
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(HercaiTheme.textMuted)
                Spacer()
                if isSelected {
                    PillTag(text: "Aktif", color: HercaiTheme.success)
                } else if case .insufficientRAM(let gb) = compat {
                    PillTag(text: "\(gb) GB+", color: HercaiTheme.redBright)
                } else if model.runtime == .codexCLI && controller.codexLoggedIn {
                    PillTag(text: "Bağlı", color: HercaiTheme.success)
                }
            }

            // Title + concise metadata
            VStack(alignment: .leading, spacing: 4) {
                Text(model.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HercaiTheme.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Text(model.runtime.displayName)
                    if model.runtime.requiresDownload {
                        Text("·")
                        Text(String(format: "%.1f GB", model.estimatedRAMGB))
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(HercaiTheme.textSecondary)
            }

            if case .downloading(let progress, let detail) = state {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress)
                        .tint(HercaiTheme.redBright)
                    HStack {
                        Text(detail)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(HercaiTheme.textMuted)
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(HercaiTheme.redBright)
                    }
                }
            } else if case .failed(let msg) = state {
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundStyle(HercaiTheme.redBright)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            // Bottom Action Row
            HStack {
                Text(model.license)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(HercaiTheme.textMuted)
                Spacer()
                actionRow
            }
        }
        .padding(15)
        .frame(minHeight: 126, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 13)
                .fill(HercaiTheme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13)
                .stroke(isSelected ? HercaiTheme.red : HercaiTheme.hairBorder, lineWidth: isSelected ? 1.4 : 1)
        )
    }

    @ViewBuilder
    private var actionRow: some View {
        HStack(spacing: 6) {
            if model.runtime == .codexCLI {
                Button("Giriş") { controller.openTerminalLogin(command: "codex login") }
                    .buttonStyle(HercaiSecondaryButton())
            } else if model.runtime == .claudeCLI {
                Button("Giriş") { controller.openTerminalLogin(command: "claude login") }
                    .buttonStyle(HercaiSecondaryButton())
            }

            switch state {
            case .notInstalled, .failed:
                if model.runtime.requiresDownload {
                    Button("İndir") { hub.download(model) }
                        .buttonStyle(HercaiPrimaryButton())
                } else {
                    Button("Yenile") { hub.refreshInstalledStates() }
                        .buttonStyle(HercaiSecondaryButton())
                }
            case .downloading:
                Button("İptal") { hub.cancelDownload(for: model.id) }
                    .buttonStyle(HercaiSecondaryButton())
            case .installed:
                if !isSelected {
                    Button("Seç") {
                        if model.role == .omni {
                            controller.selectBrainModel(model)
                        } else {
                            hub.select(model)
                            controller.log("ASR", model.name)
                        }
                    }
                    .buttonStyle(HercaiPrimaryButton())
                }
                if model.runtime.requiresDownload {
                    Button {
                        try? hub.deleteModel(model)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(HercaiSecondaryButton())
                }
            }
        }
    }
}

private struct AddCustomModelSheet: View {
    let hub: ModelHubManager
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var role: ModelRole = .omni
    @State private var runtime: ModelRuntime = .byok
    @State private var hfRepo = ""
    @State private var endpointURL = "http://127.0.0.1:11434/v1"
    @State private var estimatedRAM: Double = 2.0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Özel Model / API Ekle")
                .font(.headline)
                .foregroundStyle(HercaiTheme.textPrimary)

            Form {
                TextField("Ad", text: $name)
                Picker("Rol", selection: $role) {
                    ForEach(ModelRole.allCases, id: \.self) { Text($0.displayTitle).tag($0) }
                }
                Picker("Motor", selection: $runtime) {
                    ForEach(ModelRuntime.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                if runtime.requiresDownload {
                    TextField("Hugging Face Repo", text: $hfRepo)
                    Stepper(String(format: "RAM: %.1f GB", estimatedRAM), value: $estimatedRAM, in: 0.5...64, step: 0.5)
                } else if runtime == .byok || runtime == .anthropicAPI {
                    TextField("Base URL", text: $endpointURL)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("İptal") { dismiss() }
                    .buttonStyle(HercaiSecondaryButton())
                Button("Ekle") {
                    hub.addCustomModel(
                        name: name,
                        role: role,
                        runtime: runtime,
                        huggingFaceRepo: runtime.requiresDownload ? hfRepo : nil,
                        endpointURL: runtime.requiresDownload ? nil : endpointURL,
                        estimatedRAMGB: runtime.requiresDownload ? estimatedRAM : 0
                    )
                    dismiss()
                }
                .buttonStyle(HercaiPrimaryButton())
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(HercaiTheme.canvas)
        .preferredColorScheme(.dark)
        .tint(HercaiTheme.red)
    }
}
