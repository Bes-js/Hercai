import Foundation
import AppKit
import Observation
import HercaiCore

/// Open-source `.hercai` Skill / Plugin pack manager.
/// Stores each skill as a human-readable `.hercai` JSON file inside
/// `~/Library/Application Support/Hercai/Skills/` so users can share, edit, and import community skills.
@MainActor
@Observable
public final class SkillManager {
    public private(set) var skills: [HercaiSkill] = []
    public private(set) var lastImportStatus: String? = nil

    public let skillsDirectory: URL

    public init(directory: URL? = nil) {
        if let directory {
            self.skillsDirectory = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.skillsDirectory = appSupport
                .appendingPathComponent("Hercai", isDirectory: true)
                .appendingPathComponent("Skills", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: skillsDirectory, withIntermediateDirectories: true)
        loadOrSeedSkills()
    }

    public func reload() {
        loadOrSeedSkills()
    }

    private func loadOrSeedSkills() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: skillsDirectory, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "hercai" || $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []

        if files.isEmpty {
            for starter in HercaiSkill.starterSkills {
                save(starter)
            }
            skills = HercaiSkill.starterSkills
            return
        }

        var loaded: [HercaiSkill] = []
        let decoder = JSONDecoder()
        for url in files {
            if let data = try? Data(contentsOf: url),
               let skill = try? decoder.decode(HercaiSkill.self, from: data) {
                loaded.append(skill)
            }
        }
        skills = loaded.isEmpty ? HercaiSkill.starterSkills : loaded
    }

    public func toggleSkill(id: String) {
        guard let idx = skills.firstIndex(where: { $0.id == id }) else { return }
        skills[idx].isEnabled.toggle()
        save(skills[idx])
    }

    public func deleteSkill(id: String) {
        skills.removeAll { $0.id == id }
        let fileURL = skillsDirectory.appendingPathComponent("\(safeFilename(id)).hercai")
        try? FileManager.default.removeItem(at: fileURL)
        let jsonURL = skillsDirectory.appendingPathComponent("\(safeFilename(id)).json")
        try? FileManager.default.removeItem(at: jsonURL)
    }

    public func importSkill(from url: URL) throws -> HercaiSkill {
        let data = try Data(contentsOf: url)
        let skill = try JSONDecoder().decode(HercaiSkill.self, from: data)
        if let idx = skills.firstIndex(where: { $0.id == skill.id }) {
            skills[idx] = skill
        } else {
            skills.append(skill)
        }
        save(skill)
        lastImportStatus = "Yüklendi: \(skill.name)"
        return skill
    }

    public func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.title = ".hercai Eklenti Paketi Seç"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                _ = try importSkill(from: url)
            } catch {
                lastImportStatus = "Geçersiz eklenti dosyası"
            }
        }
    }

    public func openSkillsFolderInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([skillsDirectory])
    }

    public func activeInstructions(for prompt: String) -> String? {
        let relevant = skills.filter { $0.isRelevant(for: prompt) && !$0.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !relevant.isEmpty else { return nil }
        return relevant.map { "[\($0.name)]: \($0.instructions)" }.joined(separator: "\n")
    }

    public func enabledSkillRoutines() -> [HercaiRoutine] {
        skills.filter(\.isEnabled).flatMap(\.routines)
    }

    private func save(_ skill: HercaiSkill) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(skill) else { return }
        let url = skillsDirectory.appendingPathComponent("\(safeFilename(skill.id)).hercai")
        try? data.write(to: url, options: .atomic)
    }

    private func safeFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let str = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return str.isEmpty ? UUID().uuidString : str
    }
}
