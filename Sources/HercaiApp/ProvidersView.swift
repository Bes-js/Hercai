import SwiftUI
import HercaiCore
import HercaiModels

struct ProvidersView: View {
    @Bindable var controller: AppController
    @State private var inspected: ProviderID = .codexCLI

    private var manager: ProviderManager { controller.providers }

    private let groups: [(String, [ProviderID])] = [
        ("ABONELİK (CLI)", [.codexCLI, .claudeCLI, .antigravityCLI]),
        ("BULUT API", [.openRouter, .groq, .cerebras, .nvidiaNIM, .gemini, .anthropic, .openAI]),
        ("YEREL", [.ollama, .localLlama])
    ]

    var body: some View {
        HStack(spacing: 0) {
            // Left provider list rail
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Sağlayıcılar")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(HercaiTheme.textPrimary)
                        .padding(.horizontal, 6)

                    ForEach(groups, id: \.0) { title, items in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(title)
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.7)
                                .foregroundStyle(HercaiTheme.textMuted)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 2)

                            ForEach(items) { pid in
                                providerRailRow(pid)
                            }
                        }
                    }
                }
                .padding(18)
            }
            .frame(width: 248)
            .background(HercaiTheme.sidebar.opacity(0.65))

            Rectangle().fill(HercaiTheme.hairBorder).frame(width: 1)

            // Right dedicated provider config panel
            ScrollView {
                providerDetailPanel(for: inspected)
                    .frame(maxWidth: 560)
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(HercaiTheme.canvas)
        }
        .onAppear {
            inspected = manager.activeProviderID
        }
    }

    private func providerRailRow(_ pid: ProviderID) -> some View {
        let isFocused = inspected == pid
        let isActive = manager.activeProviderID == pid
        let ready = isProviderReady(pid)

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) { inspected = pid }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: pid.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isActive ? HercaiTheme.redBright : HercaiTheme.textSecondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 1) {
                    Text(pid.displayName)
                        .font(.system(size: 12.5, weight: isFocused ? .semibold : .medium))
                        .foregroundStyle(HercaiTheme.textPrimary)
                        .lineLimit(1)
                    Text(manager.settings(for: pid).modelID)
                        .font(.system(size: 10.5))
                        .foregroundStyle(HercaiTheme.textMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if isActive {
                    PillTag(text: "Aktif", color: HercaiTheme.success)
                } else {
                    StatusDot(color: ready ? HercaiTheme.success.opacity(0.7) : HercaiTheme.textMuted.opacity(0.4), size: 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(isFocused ? HercaiTheme.elevated : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(isActive && isFocused ? HercaiTheme.red : (isFocused ? HercaiTheme.strongBorder : Color.clear), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func providerDetailPanel(for pid: ProviderID) -> some View {
        let isActive = manager.activeProviderID == pid
        let cfg = manager.settings(for: pid)

        return VStack(alignment: .leading, spacing: 18) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11)
                        .fill(isActive ? HercaiTheme.red : HercaiTheme.elevated)
                        .frame(width: 40, height: 40)
                    Image(systemName: pid.symbolName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(pid.displayName)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(HercaiTheme.textPrimary)
                        if isActive {
                            PillTag(text: "Aktif Sağlayıcı", color: HercaiTheme.success)
                        }
                    }
                    Text(pid.categoryLabel)
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(HercaiTheme.textMuted)
                }

                Spacer()

                if !isActive {
                    Button("Aktif Et") {
                        controller.selectProvider(pid)
                    }
                    .buttonStyle(HercaiPrimaryButton())
                }
            }

            // Auth / Connection Card
            VStack(alignment: .leading, spacing: 12) {
                if pid == .codexCLI {
                    HStack {
                        HStack(spacing: 8) {
                            StatusDot(color: controller.codexLoggedIn ? HercaiTheme.success : HercaiTheme.redBright)
                            Text(controller.codexLoggedIn ? controller.codexStatusText : "Oturum kapalı")
                                .font(.system(size: 13, weight: .medium))
                        }
                        Spacer()
                        Button("Yenile") {
                            Task { await controller.refreshCodexLoginStatus() }
                        }
                        .buttonStyle(HercaiSecondaryButton())
                        Button("codex login") {
                            controller.openTerminalLogin(command: "codex login")
                        }
                        .buttonStyle(HercaiSecondaryButton())
                    }

                    Picker("Hız", selection: Binding(
                        get: { manager.settings(for: pid).reasoningEffort },
                        set: { val in manager.update(pid) { $0.reasoningEffort = val } }
                    )) {
                        Text("Hızlı (low)").tag("low")
                        Text("Dengeli (medium)").tag("medium")
                        Text("Derin (high)").tag("high")
                    }
                    .pickerStyle(.segmented)
                } else if pid == .claudeCLI {
                    HStack {
                        HStack(spacing: 8) {
                            StatusDot(color: manager.isConfigured(.claudeCLI) ? HercaiTheme.success : HercaiTheme.redBright)
                            Text(manager.isConfigured(.claudeCLI) ? "claude CLI hazır" : "claude CLI bulunamadı")
                                .font(.system(size: 13, weight: .medium))
                        }
                        Spacer()
                        Button("claude login") {
                            controller.openTerminalLogin(command: "claude login")
                        }
                        .buttonStyle(HercaiSecondaryButton())
                    }
                } else if pid == .antigravityCLI {
                    HStack {
                        HStack(spacing: 8) {
                            StatusDot(color: manager.isConfigured(.antigravityCLI) ? HercaiTheme.success : HercaiTheme.redBright)
                            Text(manager.isConfigured(.antigravityCLI) ? "agy CLI hazır" : "agy CLI kurulu değil")
                                .font(.system(size: 13, weight: .medium))
                        }
                        Spacer()
                        if !manager.isConfigured(.antigravityCLI) {
                            Button("Kur (agy)") {
                                controller.openTerminalLogin(command: "curl -fsSL https://antigravity.google/cli/install.sh | bash && ~/.local/bin/agy")
                            }
                            .buttonStyle(HercaiPrimaryButton())
                        }
                        Button("agy Giriş") {
                            controller.openTerminalLogin(command: "agy")
                        }
                        .buttonStyle(HercaiSecondaryButton())
                    }

                    Picker("Hız", selection: Binding(
                        get: { manager.settings(for: pid).reasoningEffort },
                        set: { val in manager.update(pid) { $0.reasoningEffort = val } }
                    )) {
                        Text("Hızlı (low)").tag("low")
                        Text("Dengeli (medium)").tag("medium")
                        Text("Derin (high)").tag("high")
                    }
                    .pickerStyle(.segmented)
                } else {
                    if pid.requiresAPIKey {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("API ANAHTARI")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(HercaiTheme.textMuted)
                            SecureField(apiKeyPlaceholder(for: pid), text: Binding(
                                get: { manager.settings(for: pid).apiKey },
                                set: { val in manager.update(pid) { $0.apiKey = val } }
                            ))
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .monospaced))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 8).fill(HercaiTheme.canvas))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(HercaiTheme.hairBorder, lineWidth: 1))
                        }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("BASE URL")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(HercaiTheme.textMuted)
                        TextField(pid.defaultBaseURL, text: Binding(
                            get: { manager.settings(for: pid).baseURL },
                            set: { val in manager.update(pid) { $0.baseURL = val } }
                        ))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 8).fill(HercaiTheme.canvas))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(HercaiTheme.hairBorder, lineWidth: 1))
                    }
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 13).fill(HercaiTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(HercaiTheme.hairBorder, lineWidth: 1))

            // Model Selection Card
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("MODEL")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(HercaiTheme.textMuted)
                    Spacer()
                    if pid != .codexCLI && pid != .claudeCLI && pid != .antigravityCLI {
                        Button {
                            Task { await manager.fetchAvailableModels(for: pid) }
                        } label: {
                            if manager.fetchingModelsFor == pid {
                                ProgressView().controlSize(.mini)
                            } else {
                                Label("Modelleri Çek", systemImage: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .medium))
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(HercaiTheme.redBright)
                    }
                }

                // Quick preset pills + fetched models if available
                let displayedModels = manager.fetchedModels[pid].map { Array($0.prefix(24)) } ?? pid.presetModels
                FlowPresetRow(presets: displayedModels, selected: cfg.modelID) { picked in
                    manager.update(pid) { $0.modelID = picked }
                }

                TextField("Model ID", text: Binding(
                    get: { manager.settings(for: pid).modelID },
                    set: { val in manager.update(pid) { $0.modelID = val } }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .monospaced))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 8).fill(HercaiTheme.canvas))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(HercaiTheme.hairBorder, lineWidth: 1))
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 13).fill(HercaiTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(HercaiTheme.hairBorder, lineWidth: 1))

            // Live Latency / Connectivity Test Bar
            HStack(spacing: 12) {
                Button {
                    Task { await manager.testConnection(for: pid) }
                } label: {
                    if manager.testingProvider == pid {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Test ediliyor...")
                        }
                    } else {
                        Label("Bağlantıyı Test Et", systemImage: "bolt.horizontal.fill")
                    }
                }
                .buttonStyle(HercaiSecondaryButton())
                .disabled(manager.testingProvider != nil)

                if let result = manager.testResults[pid] {
                    Text(result)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(result.hasPrefix("Bağlandı") ? HercaiTheme.success : HercaiTheme.redBright)
                        .lineLimit(2)
                }

                Spacer()

                if pid == .localLlama {
                    if controller.localServer.status.isRunning {
                        Button("Sunucuyu Durdur") { controller.localServer.stop() }
                            .buttonStyle(HercaiSecondaryButton())
                    } else {
                        Button("Sunucuyu Başlat") { Task { await controller.startLocalServerIfPossible() } }
                            .buttonStyle(HercaiPrimaryButton())
                    }
                }
            }
        }
    }

    private func isProviderReady(_ pid: ProviderID) -> Bool {
        if pid == .codexCLI { return controller.codexLoggedIn }
        if pid == .localLlama { return controller.localServer.hasLlamaServer }
        return manager.isConfigured(pid)
    }

    private func apiKeyPlaceholder(for pid: ProviderID) -> String {
        switch pid {
        case .openRouter: return "sk-or-v1-..."
        case .groq: return "gsk_..."
        case .cerebras: return "csk-..."
        case .nvidiaNIM: return "nvapi-..."
        case .gemini: return "AIza..."
        case .anthropic: return "sk-ant-..."
        case .openAI: return "sk-..."
        default: return "API Key"
        }
    }
}

private struct FlowPresetRow: View {
    let presets: [String]
    let selected: String
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(presets, id: \.self) { preset in
                    let active = selected == preset
                    Button {
                        onSelect(preset)
                    } label: {
                        Text(preset)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium, design: .monospaced))
                            .foregroundStyle(active ? .white : HercaiTheme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(active ? HercaiTheme.red : HercaiTheme.elevated))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
