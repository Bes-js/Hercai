import SwiftUI
import AppKit
import HercaiCore
import HercaiModels

enum StudioTab: String, CaseIterable, Identifiable {
    case control = "Asistan"
    case providers = "Sağlayıcılar"
    case models = "Modeller"
    case permissions = "İzinler"
    case settings = "Ayarlar"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .control: return "waveform"
        case .providers: return "server.rack"
        case .models: return "square.grid.2x2"
        case .permissions: return "hand.raised"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct StudioView: View {
    @Bindable var controller: AppController
    @Binding var selectedTab: StudioTab

    init(controller: AppController, selectedTab: Binding<StudioTab>? = nil) {
        self.controller = controller
        self._selectedTab = selectedTab ?? .constant(.control)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(HercaiTheme.hairBorder)
                .frame(width: 1)
            detailView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(HercaiTheme.canvas)
        .sheet(isPresented: $controller.showSetupFlow) {
            SetupFlowView(controller: controller) {
                controller.showSetupFlow = false
            }
        }
        .frame(minWidth: 840, minHeight: 580)
        .preferredColorScheme(.dark)
        .tint(HercaiTheme.red)
    }

    // MARK: - Flagship Minimal Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Space for macOS traffic lights + brand mark
            HStack(spacing: 10) {
                if let wm = HercaiBrandAssets.wordmark {
                    Image(nsImage: wm)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 22)
                } else {
                    Text("Hercai")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(HercaiTheme.textPrimary)
                }
                Spacer()
                StatusDot(
                    color: controller.isVoiceListening ? HercaiTheme.redBright : HercaiTheme.success,
                    pulse: controller.isVoiceListening || controller.agentState.isBusy
                )
            }
            .padding(.horizontal, 10)
            .padding(.top, 32)
            .padding(.bottom, 16)

            ForEach(StudioTab.allCases) { tab in
                let active = selectedTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) { selectedTab = tab }
                } label: {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(active ? HercaiTheme.redBright : Color.clear)
                            .frame(width: 3, height: 16)
                        Image(systemName: tab.icon)
                            .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? HercaiTheme.textPrimary : HercaiTheme.textSecondary)
                            .frame(width: 18)
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? HercaiTheme.textPrimary : HercaiTheme.textSecondary)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .padding(.trailing, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(active ? HercaiTheme.elevated : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer()

            // Quick AI cursor preview button
            Button {
                controller.previewOverlayDemo()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "cursorarrow.click.2")
                        .font(.system(size: 12))
                        .foregroundStyle(HercaiTheme.redBright)
                    Text("AI İmleci Test Et")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HercaiTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8).fill(HercaiTheme.card))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(HercaiTheme.hairBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)

            // Compact live engine dock
            Button {
                selectedTab = .providers
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        StatusDot(color: brainReady ? HercaiTheme.success : HercaiTheme.warning, size: 6)
                        Text(controller.providers.activeProviderID.displayName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(HercaiTheme.textPrimary)
                            .lineLimit(1)
                    }
                    Text("\(controller.providers.settings(for: controller.providers.activeProviderID).modelID) · \(controller.modelHub.activeASRModel?.runtime == .appleSpeech ? "macOS STT" : (controller.modelHub.activeASRModel?.name ?? "Ses"))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HercaiTheme.textMuted)
                        .lineLimit(1)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(HercaiTheme.card))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(HercaiTheme.hairBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)

            if controller.hasMissingRequiredComponents {
                Button {
                    controller.showSetupFlow = true
                } label: {
                    Label("Kurulum", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(HercaiPrimaryButton())
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
        .frame(width: 210)
        .background(HercaiTheme.sidebar)
    }

    private var brainReady: Bool {
        let active = controller.providers.activeProviderID
        if active == .codexCLI { return controller.codexLoggedIn }
        if active == .localLlama { return controller.localServer.status.isRunning }
        return controller.providers.isConfigured(active)
    }

    @ViewBuilder
    private var detailView: some View {
        switch selectedTab {
        case .control:
            AssistantCanvasView(controller: controller)
        case .providers:
            ProvidersView(controller: controller)
        case .models:
            ModelHubView(controller: controller)
        case .permissions:
            PermissionsGridView(controller: controller)
        case .settings:
            ModernSettingsView(controller: controller)
        }
    }
}

// MARK: - 1. Flagship AI Assistant Canvas + Floating Composer

private struct AssistantCanvasView: View {
    @Bindable var controller: AppController

    private let quickSuggestions: [(String, String, String)] = [
        ("Safari'de YouTube aç", "play.rectangle.fill", "Tarayıcı"),
        ("Notlar uygulamasını aç", "note.text", "Uygulama"),
        ("Aktif ekranı incele", "eye.fill", "Ekran"),
        ("AI İmleci Test Et", "cursorarrow.click.2", "Overlay")
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Subtle top header bar
            HStack {
                HStack(spacing: 8) {
                    let pid = controller.providers.activeProviderID
                    Text("\(pid.shortName) · \(controller.providers.settings(for: pid).modelID)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HercaiTheme.textPrimary)
                    if controller.agentState.isBusy {
                        PillTag(text: controller.agentState.displayTitle, color: HercaiTheme.redBright)
                    } else if case .error = controller.agentState {
                        PillTag(text: "Model Hatası", color: HercaiTheme.redBright)
                    }
                }
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        controller.showAITraceInChat.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text("AI Akışı")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(controller.showAITraceInChat ? HercaiTheme.redBright : HercaiTheme.textMuted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(controller.showAITraceInChat ? HercaiTheme.red.opacity(0.14) : HercaiTheme.card)
                    )
                    .overlay(
                        Capsule().stroke(
                            controller.showAITraceInChat ? HercaiTheme.red.opacity(0.45) : HercaiTheme.hairBorder,
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
                .help("AI’a giden istek ve gelen yanıtları sohbette göster/gizle")

                if !controller.timeline.isEmpty {
                    Button {
                        withAnimation { controller.clearConversation() }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundStyle(HercaiTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .help("Geçmişi temizle")
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 10)

            // Main conversation / empty hero area
            if controller.timeline.isEmpty {
                Spacer()
                VStack(spacing: 22) {
                    HercaiVoiceOrb(
                        isListening: controller.isVoiceListening,
                        isBusy: controller.agentState.isBusy,
                        audioLevel: controller.voiceInputLevel
                    )
                    .onTapGesture { controller.toggleVoiceListening() }

                    VStack(spacing: 6) {
                        Text(controller.isVoiceListening
                             ? (controller.livePartialTranscript.isEmpty ? "Dinliyorum..." : controller.livePartialTranscript)
                             : "Ne yapalım?")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(HercaiTheme.textPrimary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text(controller.modelHub.activeASRModel?.name ?? "")
                            .font(.system(size: 12))
                            .foregroundStyle(HercaiTheme.textMuted)
                    }

                    // 2x2 clean suggestion cards
                    LazyVGrid(columns: [GridItem(.fixed(220), spacing: 10), GridItem(.fixed(220), spacing: 10)], spacing: 10) {
                        ForEach(quickSuggestions, id: \.0) { item in
                            Button {
                                if item.0 == "AI İmleci Test Et" {
                                    controller.previewOverlayDemo()
                                } else if item.0 == "Aktif ekranı incele" {
                                    controller.inspectCurrentScreen()
                                } else {
                                    controller.runPrompt(item.0)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.1)
                                        .font(.system(size: 13))
                                        .foregroundStyle(HercaiTheme.redBright)
                                        .frame(width: 24, height: 24)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(HercaiTheme.red.opacity(0.14)))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.0)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(HercaiTheme.textPrimary)
                                            .lineLimit(1)
                                        Text(item.2)
                                            .font(.system(size: 10))
                                            .foregroundStyle(HercaiTheme.textMuted)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 11).fill(HercaiTheme.card))
                                .overlay(RoundedRectangle(cornerRadius: 11).stroke(HercaiTheme.hairBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 24)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(controller.timeline) { item in
                                if case .aiExchange = item.kind, !controller.showAITraceInChat {
                                    EmptyView()
                                } else {
                                    TimelineBubbleRow(item: item)
                                        .id(item.id)
                                }
                            }
                            if controller.agentState.isBusy {
                                HStack(spacing: 10) {
                                    StatusDot(color: HercaiTheme.redBright, size: 7, pulse: true)
                                    Text(controller.agentState.displayTitle)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(HercaiTheme.textSecondary)
                                }
                                .padding(.leading, 4)
                                .id("busy-row")
                            }
                        }
                        .frame(maxWidth: 720)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                    }
                    .onChange(of: controller.timeline.count) { _, _ in
                        if let last = controller.timeline.last {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }

            // High-risk approval card (only shown when needed)
            if let pending = controller.pendingApprovalAction {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(HercaiTheme.warning)
                    Text(pending.summary)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(HercaiTheme.textPrimary)
                    Spacer()
                    Button("Reddet") { controller.resolveApproval(approved: false) }
                        .buttonStyle(HercaiSecondaryButton())
                    Button("Onayla") { controller.resolveApproval(approved: true) }
                        .buttonStyle(HercaiPrimaryButton())
                }
                .padding(12)
                .frame(maxWidth: 720)
                .background(RoundedRectangle(cornerRadius: 12).fill(HercaiTheme.card))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(HercaiTheme.warning.opacity(0.6), lineWidth: 1))
                .padding(.horizontal, 24)
                .padding(.bottom, 10)
            }

            // Floating AI Composer Dock
            FloatingComposer(controller: controller)
                .frame(maxWidth: 720)
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
        }
        .background(HercaiTheme.canvas)
    }
}

struct TimelineBubbleRow: View {
    let item: TimelineItem

    var body: some View {
        switch item.kind {
        case .user:
            HStack {
                Spacer(minLength: 32)
                Text(item.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(HercaiTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
                    .textSelection(.enabled)
            }

        case .assistant:
            HStack(alignment: .top, spacing: 8) {
                if let mark = HercaiBrandAssets.mark {
                    Image(nsImage: mark)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 14, height: 14)
                        .padding(.top, 2)
                }
                Text(item.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(HercaiTheme.textPrimary)
                    .textSelection(.enabled)
                Spacer(minLength: 12)
            }

        case .action(let icon):
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                    .foregroundStyle(HercaiTheme.success)
                Text(item.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HercaiTheme.textSecondary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.04)))

        case .aiExchange(let trace):
            AIExchangeTraceCard(trace: trace, stepLabel: item.detail)

        case .error:
            ChatErrorCard(item: item)
        }
    }
}

private struct ChatErrorCard: View {
    let item: TimelineItem
    @State private var showTrace: Bool = false
    @State private var copied: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HercaiTheme.redBright)
                Text("AI Model Hatası")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HercaiTheme.redBright)
                if let detail = item.detail, !detail.isEmpty {
                    Text("· \(detail)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HercaiTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if let trace = item.trace {
                    if let code = trace.statusCode {
                        PillTag(text: "Kod \(code)", color: HercaiTheme.redBright)
                    }
                    if trace.durationMs > 0 {
                        Text(formatDuration(trace.durationMs))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(HercaiTheme.textMuted)
                    }
                }
                Button {
                    copyToPasteboard(item.title)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(copied ? HercaiTheme.success : HercaiTheme.textMuted)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Hata mesajını kopyala")
            }

            Text(item.title)
                .font(.system(size: 12.5))
                .foregroundStyle(HercaiTheme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let trace = item.trace {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { showTrace.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showTrace ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Giden İstek & Gelen Hata Yanıtını \(showTrace ? "Gizle" : "Göster")")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(HercaiTheme.redBright)
                    .padding(.top, 2)
                }
                .buttonStyle(.plain)
                .pointerCursor()

                if showTrace {
                    AIExchangePayloadInspector(trace: trace)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(HercaiTheme.red.opacity(0.11)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(HercaiTheme.red.opacity(0.55), lineWidth: 1))
    }
}

private struct AIExchangeTraceCard: View {
    let trace: AIExchangeTrace
    let stepLabel: String?
    @State private var isExpanded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.left.arrow.right.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(trace.isError ? HercaiTheme.redBright : HercaiTheme.textSecondary)

                    Text("AI İstek / Yanıt")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(HercaiTheme.textPrimary)

                    Text("· \(trace.providerName) (\(trace.modelName))")
                        .font(.system(size: 11))
                        .foregroundStyle(HercaiTheme.textMuted)
                        .lineLimit(1)

                    if let stepLabel, !stepLabel.isEmpty {
                        PillTag(text: stepLabel, color: HercaiTheme.textSecondary)
                    }

                    Spacer()

                    if let code = trace.statusCode {
                        let statusText = code == 0 ? "OK" : "\(code)"
                        PillTag(
                            text: statusText,
                            color: (code == 0 || (200...299).contains(code)) ? HercaiTheme.success : HercaiTheme.redBright
                        )
                    }

                    Text(formatDuration(trace.durationMs))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(HercaiTheme.textMuted)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HercaiTheme.textMuted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()

            if isExpanded {
                AIExchangePayloadInspector(trace: trace)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
    }
}

private struct AIExchangePayloadInspector: View {
    let trace: AIExchangeTrace
    @State private var selectedPane: Int = 0 // 0: İkisi, 1: Giden, 2: Gelen
    @State private var copiedTag: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(trace.endpointOrCommand)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(HercaiTheme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                HStack(spacing: 4) {
                    paneButton("Tümü", index: 0)
                    paneButton("Giden", index: 1)
                    paneButton("Gelen", index: 2)
                }
            }

            if selectedPane == 0 || selectedPane == 1 {
                payloadBox(
                    title: "Giden İstek (Request)",
                    icon: "arrow.up.right.circle.fill",
                    accent: HercaiTheme.textSecondary,
                    content: trace.requestText,
                    copyKey: "req"
                )
            }

            if selectedPane == 0 || selectedPane == 2 {
                payloadBox(
                    title: trace.isError ? "Gelen Hata Yanıtı (Response)" : "Gelen Yanıt (Response)",
                    icon: "arrow.down.left.circle.fill",
                    accent: trace.isError ? HercaiTheme.redBright : HercaiTheme.success,
                    content: prettyPrintedIfJSON(trace.responseText),
                    copyKey: "res"
                )
            }
        }
        .padding(.top, 2)
    }

    private func paneButton(_ label: String, index: Int) -> some View {
        let active = selectedPane == index
        return Button {
            selectedPane = index
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .white : HercaiTheme.textMuted)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(active ? HercaiTheme.red : HercaiTheme.elevated))
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private func payloadBox(
        title: String,
        icon: String,
        accent: Color,
        content: String,
        copyKey: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HercaiTheme.textPrimary)
                Spacer()
                Button {
                    copyToPasteboard(content)
                    copiedTag = copyKey
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        if copiedTag == copyKey { copiedTag = nil }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedTag == copyKey ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                        Text(copiedTag == copyKey ? "Kopyalandı" : "Kopyala")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(copiedTag == copyKey ? HercaiTheme.success : HercaiTheme.textMuted)
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }

            ScrollView(.vertical, showsIndicators: false) {
                Text(content.isEmpty ? "(boş)" : content)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(HercaiTheme.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(HideEnclosingScrollbars())
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: 160)
            .background(RoundedRectangle(cornerRadius: 7).fill(HercaiTheme.canvas))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(HercaiTheme.hairBorder, lineWidth: 0.8))
        }
    }
}

private func formatDuration(_ ms: Int) -> String {
    if ms >= 1000 {
        return String(format: "%.1fs", Double(ms) / 1000.0)
    }
    return "\(ms)ms"
}

private func prettyPrintedIfJSON(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let data = trimmed.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data),
          let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
          let out = String(data: pretty, encoding: .utf8) else {
        return text
    }
    return out
}

private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private struct FloatingComposer: View {
    @Bindable var controller: AppController

    var body: some View {
        let asrModels = controller.modelHub.models(for: .asr)

        VStack(spacing: 10) {
            TextField("Hercai’ye yaz veya mikrofona bas...", text: $controller.commandInput)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(HercaiTheme.textPrimary)
                .onSubmit { controller.submitCommand() }

            HStack(spacing: 8) {
                // Inline Provider Switcher Pill (Codex, Claude CLI, OpenRouter, Gemini, Claude API, OpenAI, Ollama, Local)
                Menu {
                    ForEach(ProviderID.allCases) { pid in
                        let cfg = controller.providers.settings(for: pid)
                        Button {
                            controller.selectProvider(pid)
                        } label: {
                            let labelText = "\(pid.displayName) (\(cfg.modelID))"
                            if pid == controller.providers.activeProviderID {
                                Label(labelText, systemImage: "checkmark")
                            } else {
                                Text(labelText)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: controller.providers.activeProviderID.symbolName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(HercaiTheme.redBright)
                        Text(shortBrainName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HercaiTheme.textSecondary)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9))
                            .foregroundStyle(HercaiTheme.textMuted)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(HercaiTheme.elevated))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                // Inline Voice / STT Switcher Pill
                Menu {
                    ForEach(asrModels) { m in
                        Button {
                            controller.modelHub.selectedASRModelID = m.id
                            controller.log("ASR", m.name)
                        } label: {
                            if m.id == controller.modelHub.selectedASRModelID {
                                Label(m.name, systemImage: "checkmark")
                            } else {
                                Text(m.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform")
                            .font(.system(size: 10.5))
                            .foregroundStyle(HercaiTheme.textMuted)
                        Text(shortASRName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HercaiTheme.textSecondary)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9))
                            .foregroundStyle(HercaiTheme.textMuted)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(HercaiTheme.elevated))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer()

                // Live Mic Button with animated equalizer
                Button {
                    controller.toggleVoiceListening()
                } label: {
                    Group {
                        if controller.isVoiceListening {
                            LiveVoiceBars(level: controller.voiceInputLevel, active: controller.isVoiceSpeechActive)
                                .padding(.horizontal, 10)
                        } else {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(HercaiTheme.textPrimary)
                                .frame(width: 32, height: 32)
                        }
                    }
                    .frame(height: 32)
                    .background(
                        Capsule().fill(controller.isVoiceListening ? HercaiTheme.red : HercaiTheme.elevated)
                    )
                }
                .buttonStyle(.plain)
                .help(controller.isVoiceListening ? "Dinlemeyi durdur" : "Sesli dinle")

                // Send / Stop circular button
                if controller.agentState.isBusy {
                    Button {
                        controller.interrupt(reason: "Durdur")
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(HercaiTheme.red))
                    }
                    .buttonStyle(.plain)
                } else {
                    let canSend = !controller.commandInput.trimmingCharacters(in: .whitespaces).isEmpty
                    Button {
                        controller.submitCommand()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(canSend ? HercaiTheme.red : HercaiTheme.elevated))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(HercaiTheme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(
                    controller.audio.isListening ? HercaiTheme.red : HercaiTheme.strongBorder,
                    lineWidth: controller.audio.isListening ? 1.4 : 1
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }

    private var shortBrainName: String {
        let pid = controller.providers.activeProviderID
        let model = controller.providers.settings(for: pid).modelID
        if model.isEmpty { return pid.shortName }
        let shortModel = model.split(separator: "/").last.map(String.init) ?? model
        return "\(pid.shortName) · \(shortModel)"
    }

    private var shortASRName: String {
        guard let m = controller.modelHub.activeASRModel else { return "Ses" }
        if m.runtime == .appleSpeech { return "macOS STT" }
        return m.name.components(separatedBy: " (").first ?? m.name
    }
}

// MARK: - 2. Permissions 2x2 Visual Grid

private struct PermissionsGridView: View {
    let controller: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("İzinler")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(HercaiTheme.textPrimary)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                permCard(
                    title: "Erişilebilirlik",
                    icon: "cursorarrow.click",
                    granted: controller.permissions.status.accessibility,
                    reset: { controller.permissions.resetAndRequestAccessibility() },
                    grant: { controller.permissions.requestAccessibilityPrompt() }
                )
                permCard(
                    title: "Ekran Kaydı",
                    icon: "rectangle.dashed.badge.record",
                    granted: controller.permissions.status.screenRecording,
                    grant: { controller.permissions.requestScreenRecording() }
                )
                permCard(
                    title: "Mikrofon",
                    icon: "mic.fill",
                    granted: controller.permissions.status.microphone,
                    grant: { Task { await controller.permissions.requestMicrophone() } }
                )
                permCard(
                    title: "Konuşma Tanıma",
                    icon: "waveform",
                    granted: controller.permissions.status.speechRecognition,
                    grant: { Task { await controller.permissions.requestSpeechRecognition() } }
                )
            }
            Spacer()
        }
        .padding(24)
        .background(HercaiTheme.canvas)
        .onAppear { controller.permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.permissions.refresh()
        }
        .task {
            while !Task.isCancelled {
                controller.permissions.refresh()
                try? await Task.sleep(for: .milliseconds(1200))
            }
        }
    }

    private func permCard(
        title: String,
        icon: String,
        granted: Bool,
        reset: (() -> Void)? = nil,
        grant: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(granted ? HercaiTheme.success : HercaiTheme.redBright)
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 9)
                            .fill((granted ? HercaiTheme.success : HercaiTheme.red).opacity(0.14))
                    )
                Spacer()
                PillTag(text: granted ? "Açık" : "Gerekli", color: granted ? HercaiTheme.success : HercaiTheme.redBright)
            }

            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HercaiTheme.textPrimary)
                Spacer()
                if !granted {
                    if let reset {
                        Button("Yenile", action: reset)
                            .buttonStyle(HercaiSecondaryButton())
                    }
                    Button("İzin Ver", action: grant)
                        .buttonStyle(HercaiPrimaryButton())
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 13).fill(HercaiTheme.card))
        .overlay(
            RoundedRectangle(cornerRadius: 13)
                .stroke(granted ? HercaiTheme.hairBorder : HercaiTheme.red.opacity(0.55), lineWidth: 1)
        )
    }
}

// MARK: - 3. Clean Modern Settings Cards

private struct ModernSettingsView: View {
    @Bindable var controller: AppController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Ayarlar")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(HercaiTheme.textPrimary)

                // Voice & STT Card
                settingsCard(eyebrow: "SES ALGILAMA (SPEECH-TO-TEXT)") {
                    let asrModels = controller.modelHub.models(for: .asr)
                    Picker("Motor", selection: Binding(
                        get: { controller.modelHub.selectedASRModelID },
                        set: { id in
                            controller.modelHub.selectedASRModelID = id
                            if let m = asrModels.first(where: { $0.id == id }) {
                                controller.log("ASR", m.name)
                            }
                        }
                    )) {
                        ForEach(asrModels) { m in
                            Text(m.name).tag(m.id)
                        }
                    }

                    if controller.modelHub.activeASRModel?.runtime == .appleSpeech {
                        Toggle("Cihaz içi (On-Device) macOS transkripti", isOn: $controller.preferOnDeviceSystemSpeech)
                            .toggleStyle(.switch)
                    }

                    Picker("Dil", selection: $controller.preferredLanguage) {
                        Text("Türkçe").tag("tr-TR")
                        Text("English").tag("en-US")
                        Text("Otomatik").tag("auto")
                    }
                    .pickerStyle(.segmented)
                }

                // Hugging Face Token (only for local downloads)
                settingsCard(eyebrow: "HUGGING FACE (YEREL İNDİRME)") {
                    styledSecureField("HF Token (opsiyonel)", text: Binding(
                        get: { controller.modelHub.huggingFaceToken },
                        set: { controller.modelHub.huggingFaceToken = $0 }
                    ))
                }

                // Zero-Image Perception Card
                settingsCard(eyebrow: "EKRAN ALGILAMA (SIFIR-RESİM)") {
                    Toggle("Sıfır-Resim Modu (AX + Tarayıcı DOM + M2 Yerel OCR)", isOn: $controller.zeroImageMode)
                        .toggleStyle(.switch)
                }

                // Safety Card
                settingsCard(eyebrow: "GÜVENLİK") {
                    Toggle("Tıklama ve yazmayı otomatik onayla", isOn: $controller.autoApproveMediumRisk)
                        .toggleStyle(.switch)
                }
            }
            .frame(maxWidth: 620)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(HercaiTheme.canvas)
    }

    private func settingsCard<Content: View>(eyebrow: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(eyebrow)
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.7)
                .foregroundStyle(HercaiTheme.textMuted)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 13).fill(HercaiTheme.card))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(HercaiTheme.hairBorder, lineWidth: 1))
    }

    private func styledField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(HercaiTheme.canvas))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(HercaiTheme.hairBorder, lineWidth: 1))
    }

    private func styledSecureField(_ placeholder: String, text: Binding<String>) -> some View {
        SecureField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(HercaiTheme.canvas))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(HercaiTheme.hairBorder, lineWidth: 1))
    }
}
