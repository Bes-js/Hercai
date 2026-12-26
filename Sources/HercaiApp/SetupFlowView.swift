import SwiftUI
import HercaiCore
import HercaiModels

struct SetupFlowView: View {
    @Bindable var controller: AppController
    let onFinish: () -> Void

    @State private var isAutoInstalling = false

    private var activeOmni: ModelDescriptor? { controller.modelHub.activeOmniModel }
    private var activeASR: ModelDescriptor? { controller.modelHub.activeASRModel }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(HercaiTheme.red)
                        .frame(width: 34, height: 34)
                    Image(systemName: "cursorarrow.motionlines")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hercai Kurulumu")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(HercaiTheme.textPrimary)
                    Text("\(controller.modelHub.hardware.chipName) · \(controller.modelHub.hardware.totalRAMGB) GB")
                        .font(.system(size: 11))
                        .foregroundStyle(HercaiTheme.textMuted)
                }
                Spacer()
            }
            .padding(18)
            .background(HercaiTheme.sidebar)

            Rectangle().fill(HercaiTheme.hairBorder).frame(height: 1)

            ScrollView {
                VStack(spacing: 10) {
                    rowCard(
                        title: "llama-server",
                        ready: controller.localServer.hasLlamaServer,
                        busy: controller.localServer.isInstallingRuntime,
                        detail: controller.localServer.latestInstallLine
                    ) {
                        Task { _ = await controller.localServer.installLlamaCppViaHomebrew() }
                    }

                    rowCard(
                        title: "mlx-audio (Qwen3-ASR)",
                        ready: controller.localServer.hasMLXAudio,
                        busy: controller.localServer.isInstallingASRRuntime,
                        detail: controller.localServer.latestASRInstallLine
                    ) {
                        Task { _ = await controller.localServer.installMLXAudioVenv() }
                    }

                    if let omni = activeOmni, omni.runtime.requiresDownload {
                        modelCard(omni)
                    }
                    if let asr = activeASR, asr.runtime.requiresDownload {
                        modelCard(asr)
                    }

                    permCard("Erişilebilirlik", granted: controller.permissions.status.accessibility) {
                        controller.permissions.resetAndRequestAccessibility()
                    }
                    permCard("Ekran Kaydı", granted: controller.permissions.status.screenRecording) {
                        controller.permissions.requestScreenRecording()
                    }
                    permCard("Mikrofon", granted: controller.permissions.status.microphone) {
                        Task { await controller.permissions.requestMicrophone() }
                    }
                }
                .padding(18)
            }
            .background(HercaiTheme.canvas)

            Rectangle().fill(HercaiTheme.hairBorder).frame(height: 1)

            HStack {
                Button("Atla") { onFinish() }
                    .buttonStyle(HercaiSecondaryButton())
                Spacer()
                if isAutoInstalling {
                    ProgressView().controlSize(.small).tint(HercaiTheme.redBright)
                } else {
                    Button("Eksikleri Kur") { Task { await installMissing() } }
                        .buttonStyle(HercaiPrimaryButton())
                }
                Button("Tamam") { onFinish() }
                    .buttonStyle(HercaiSecondaryButton())
            }
            .padding(16)
            .background(HercaiTheme.sidebar)
        }
        .frame(width: 500, height: 470)
        .preferredColorScheme(.dark)
        .tint(HercaiTheme.red)
        .task {
            while !Task.isCancelled {
                controller.permissions.refresh()
                try? await Task.sleep(for: .milliseconds(1400))
            }
        }
    }

    private func rowCard(title: String, ready: Bool, busy: Bool, detail: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(HercaiTheme.textPrimary)
                Spacer()
                if ready {
                    PillTag(text: "Hazır", color: HercaiTheme.success)
                } else if busy {
                    ProgressView().controlSize(.small).tint(HercaiTheme.redBright)
                } else {
                    Button("Kur", action: action).buttonStyle(HercaiPrimaryButton())
                }
            }
            if busy && !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(HercaiTheme.textMuted)
                    .lineLimit(1)
            }
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 11).fill(HercaiTheme.card))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(HercaiTheme.hairBorder, lineWidth: 1))
    }

    private func modelCard(_ model: ModelDescriptor) -> some View {
        let state = controller.modelHub.states[model.id] ?? .notInstalled
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(HercaiTheme.textPrimary)
                Spacer()
                switch state {
                case .installed:
                    PillTag(text: "Hazır", color: HercaiTheme.success)
                case .downloading(let p, _):
                    Text("\(Int(p * 100))%").font(.caption.monospacedDigit()).foregroundStyle(HercaiTheme.redBright)
                case .notInstalled, .failed:
                    Button("İndir") { controller.modelHub.download(model) }.buttonStyle(HercaiPrimaryButton())
                }
            }
            if case .downloading(let p, _) = state {
                ProgressView(value: p).tint(HercaiTheme.redBright)
            }
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 11).fill(HercaiTheme.card))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(HercaiTheme.hairBorder, lineWidth: 1))
    }

    private func permCard(_ title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(HercaiTheme.textPrimary)
            Spacer()
            if granted {
                PillTag(text: "Açık", color: HercaiTheme.success)
            } else {
                Button("İzin Ver", action: action).buttonStyle(HercaiSecondaryButton())
            }
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 11).fill(HercaiTheme.card))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(HercaiTheme.hairBorder, lineWidth: 1))
    }

    private func installMissing() async {
        isAutoInstalling = true
        defer { isAutoInstalling = false }
        if let omni = activeOmni, omni.runtime.requiresDownload,
           controller.modelHub.states[omni.id]?.isInstalled != true {
            controller.modelHub.download(omni)
        }
        if let asr = activeASR, asr.runtime.requiresDownload,
           controller.modelHub.states[asr.id]?.isInstalled != true {
            controller.modelHub.download(asr)
        }
        if !controller.localServer.hasLlamaServer {
            _ = await controller.localServer.installLlamaCppViaHomebrew()
        }
        if !controller.localServer.hasMLXAudio {
            _ = await controller.localServer.installMLXAudioVenv()
        }
    }
}
