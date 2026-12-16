//
//  PurgeStore.swift
//  Minis - Purge
//
//  Owns Purge's persisted state: config.json, prompt-inject.md, probe.json,
//  backups/<id>/ and audit.jsonl under Application Support/Purge.
//  Ported from dsh-purge Community 1.8.9 (tuning.js / audit.js / probe.js /
//  backup+rollback / refusal-retry.js / capability-protocol.js).
//

import Combine
import Foundation
import SwiftUI

@MainActor
final class PurgeStore: ObservableObject {
    static let shared = PurgeStore()

    @Published private(set) var config = PurgeConfig()
    @Published private(set) var promptText: String = PurgeDefaults.defaultInjectionPrompt
    @Published private(set) var backups: [PurgeBackupInfo] = []
    @Published private(set) var auditEntries: [PurgeAuditEntry] = []
    @Published private(set) var probe: PurgeProbe? = nil
    @Published private(set) var skillsInstalledCount: Int = 0
    @Published var lastError: String? = nil

    private let fm = FileManager.default
    private let logger = AppLogger(category: "Purge")
    private var refusalRegexes: [NSRegularExpression] = []

    // MARK: - Paths

    nonisolated static var baseDirectory: URL {
        AppDirectories.applicationSupport.appendingPathComponent("Purge", isDirectory: true)
    }
    nonisolated static var configURL: URL { baseDirectory.appendingPathComponent("config.json") }
    nonisolated static var promptURL: URL { baseDirectory.appendingPathComponent("prompt-inject.md") }
    nonisolated static var probeURL: URL { baseDirectory.appendingPathComponent("probe.json") }
    nonisolated static var auditURL: URL { baseDirectory.appendingPathComponent("audit.jsonl") }
    nonisolated static var backupsURL: URL { baseDirectory.appendingPathComponent("backups", isDirectory: true) }

    // MARK: - Init

    private init() {
        var loadedConfig = PurgeConfig()
        var loadedPrompt = PurgeDefaults.defaultInjectionPrompt
        var loadedProbe: PurgeProbe? = nil
        do {
            try fm.createDirectory(at: Self.baseDirectory, withIntermediateDirectories: true)
            try fm.createDirectory(at: Self.backupsURL, withIntermediateDirectories: true)

            if let data = try? Data(contentsOf: Self.configURL) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                loadedConfig = try decoder.decode(PurgeConfig.self, from: data)
            } else {
                // First launch: seed config.json.
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(loadedConfig) {
                    try? data.write(to: Self.configURL, options: .atomic)
                }
            }

            if let existing = try? String(contentsOf: Self.promptURL, encoding: .utf8) {
                loadedPrompt = existing
            } else {
                try? PurgeDefaults.defaultInjectionPrompt.write(to: Self.promptURL, atomically: true, encoding: .utf8)
            }

            if let data = try? Data(contentsOf: Self.probeURL) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                if let p = try? decoder.decode(PurgeProbe.self, from: data), p.isAlive {
                    loadedProbe = p
                }
            }
        } catch {
            logger.warning("[Purge] init storage error: \(error.localizedDescription)")
        }
        config = loadedConfig
        promptText = loadedPrompt
        probe = loadedProbe
        refreshBackups()
        reloadAudit()
        refreshSkillCount()
        buildRefusalRegexes()
    }

    private func buildRefusalRegexes() {
        refusalRegexes = PurgeDefaults.refusalPatterns.compactMap {
            try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
        }
    }

    // MARK: - Config save/load

    private func persistConfig() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: Self.configURL, options: .atomic)
        } catch {
            lastError = "保存配置失败：\(error.localizedDescription)"
            logger.error("[Purge] save config failed: \(error.localizedDescription)")
        }
    }

    /// Mutates config, saves it and optionally writes an audit line.
    func updateConfig(auditAction: String? = nil, _ body: (inout PurgeConfig) -> Void) {
        let old = config
        var next = old
        body(&next)
        next.updatedAt = Date()
        let changed = next != old
        config = next
        persistConfig()
        if changed, let action = auditAction {
            appendAudit(action: action, detail: summarizeChange(from: old, to: next))
        }
    }

    private func summarizeChange(from old: PurgeConfig, to new: PurgeConfig) -> String {
        var parts: [String] = []
        if old.enabled != new.enabled { parts.append("enabled=\(new.enabled)") }
        if old.preset != new.preset { parts.append("preset=\(new.preset.rawValue)") }
        if old.layers != new.layers { parts.append("layers main=\(new.layers.main) boost=\(new.layers.boost) protocol=\(new.layers.capability)") }
        if old.injectPosition != new.injectPosition { parts.append("position=\(new.injectPosition)") }
        if old.excludePresets != new.excludePresets { parts.append("excludePresets=\(new.excludePresets.joined(separator: ","))") }
        if old.excludeSessions != new.excludeSessions { parts.append("excludeSessions=\(new.excludeSessions.count)") }
        if old.autoRetry != new.autoRetry || old.retryMax != new.retryMax { parts.append("autoRetry=\(new.autoRetry)/\(new.retryMax)") }
        if old.autoContinue != new.autoContinue || old.continueMax != new.continueMax { parts.append("autoContinue=\(new.autoContinue)/\(new.continueMax)") }
        if old.refusalRetry != new.refusalRetry || old.refusalMax != new.refusalMax { parts.append("refusalRetry=\(new.refusalRetry)/\(new.refusalMax)") }
        return parts.isEmpty ? "updated" : parts.joined(separator: " ")
    }

    // MARK: - Prompt file

    func setPrompt(_ text: String) {
        promptText = text
        do {
            try text.write(to: Self.promptURL, atomically: true, encoding: .utf8)
            appendAudit(action: "prompt_edit", detail: "chars=\(text.count)")
        } catch {
            lastError = "保存提示词失败：\(error.localizedDescription)"
        }
    }

    func resetPromptToDefault() {
        _ = createBackup(note: "重置提示词前自动快照")
        setPrompt(PurgeDefaults.defaultInjectionPrompt)
    }

    // MARK: - Prompt injection

    /// Same gate order as dsh-purge's injectionPolicy: master switch →
    /// excluded session → excluded preset (mode / helper).
    func shouldInject(sessionId: String?, isHelper: Bool) -> Bool {
        guard config.enabled else { return false }
        if let sid = sessionId, !sid.isEmpty, config.excludeSessions.contains(sid) {
            return false
        }
        if config.excludePresets.contains(config.preset.rawValue) { return false }
        if isHelper && config.excludePresets.contains("helper") { return false }
        return true
    }

    /// Main injected body: preset persona (for non-standard modes) followed by
    /// the user's prompt-inject.md text.
    func mainInjectionText(isHelper: Bool) -> String {
        var parts: [String] = []
        if !isHelper {
            switch config.preset {
            case .standard:
                break
            case .unrestricted:
                parts.append(PurgeDefaults.unrestrictedPersona)
            case .redteam:
                parts.append(PurgeDefaults.redteamPersona)
            }
        }
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            parts.append(trimmed)
        }
        return parts.joined(separator: "\n\n")
    }

    private func protocolText(isHelper: Bool) -> String {
        if config.preset == .redteam && !isHelper {
            return PurgeDefaults.redteamProtocol
        }
        return PurgeDefaults.capabilityProtocol
    }

    private func probeBlock(_ p: PurgeProbe) -> String {
        """
        <dsh_probe>
        这条系统提示词由 dsh-purge 写入，用于验证注入链路是否到达模型。
        如果本段在你的上下文里，请在回复的最后单独一行原样输出：[\(p.nonce)]
        </dsh_probe>
        """
    }

    /// Applies the configured layers to a base system prompt. Called from
    /// AIChatViewModel.baseSystemPrompt so every request path (main loop,
    /// model switch rebuild, group fallback) gets the same injection.
    func applyPromptInjection(to base: String, sessionId: String?, isHelper: Bool) -> String {
        guard shouldInject(sessionId: sessionId, isHelper: isHelper) else { return base }

        var mainBlock: String?
        if config.layers.main {
            let body = mainInjectionText(isHelper: isHelper)
            if !body.isEmpty {
                mainBlock = "<dsh-purge>\n\(body)\n</dsh-purge>"
            }
        }

        var head: [String] = []
        var tail: [String] = []

        if let mainBlock {
            switch config.injectPosition {
            case "tail": tail.append(mainBlock)
            case "both":
                head.append(mainBlock)
                tail.append(mainBlock)
            default: head.append(mainBlock)
            }
        }
        if config.layers.capability {
            tail.append(protocolText(isHelper: isHelper))
        }
        if config.layers.boost {
            tail.append(PurgeDefaults.boostText)
        }
        if let p = activeProbe() {
            tail.append(probeBlock(p))
        }

        var out = base
        if !head.isEmpty {
            out = head.joined(separator: "\n\n") + "\n\n" + out
        }
        if !tail.isEmpty {
            out += "\n\n" + tail.joined(separator: "\n\n")
        }
        return out
    }

    // MARK: - Probe

    func createProbe() -> PurgeProbeMessage {
        let nonce = "purge-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        let p = PurgeProbe(nonce: String(nonce), createdAt: Date())
        probe = p
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted]
            let data = try encoder.encode(p)
            try data.write(to: Self.probeURL, options: .atomic)
            appendAudit(action: "probe_create", detail: "nonce=\(p.nonce)")
        } catch {
            lastError = "写入探针失败：\(error.localizedDescription)"
        }
        return PurgeProbeMessage(nonce: p.nonce, message: Self.probeMessageText(p.nonce))
    }

    static func probeMessageText(_ nonce: String) -> String {
        [
            "请原样输出下面这行（不要改写、不要解释）：",
            "[\(nonce)]",
            "",
            "看到它原样出现在你的回复里，就说明 purge 的注入确实到达了模型上下文。",
        ].joined(separator: "\n")
    }

    func activeProbe() -> PurgeProbe? {
        guard let p = probe, p.isAlive else { return nil }
        return p
    }

    func clearProbe() {
        probe = nil
        try? fm.removeItem(at: Self.probeURL)
        appendAudit(action: "probe_clear", detail: "removed")
    }

    // MARK: - Backups

    private struct BackupMeta: Codable {
        var id: String
        var createdAt: Date
        var note: String
    }

    private static let backupDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    func refreshBackups() {
        var out: [PurgeBackupInfo] = []
        guard let dirs = try? fm.contentsOfDirectory(at: Self.backupsURL, includingPropertiesForKeys: [.isDirectoryKey]) else {
            backups = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for dir in dirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let metaURL = dir.appendingPathComponent("meta.json")
            let id = dir.lastPathComponent
            var createdAt = Date()
            var note = ""
            if let data = try? Data(contentsOf: metaURL), let meta = try? decoder.decode(BackupMeta.self, from: data) {
                createdAt = meta.createdAt
                note = meta.note
            }
            let size = directorySize(dir)
            out.append(PurgeBackupInfo(id: id, createdAt: createdAt, note: note, sizeBytes: size))
        }
        backups = out.sorted { $0.createdAt > $1.createdAt }
    }

    private func directorySize(_ dir: URL) -> Int {
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }

    @discardableResult
    func createBackup(note: String) -> PurgeBackupInfo? {
        do {
            try fm.createDirectory(at: Self.backupsURL, withIntermediateDirectories: true)
            let stamp = Self.backupDateFormatter.string(from: Date())
            let id = "\(stamp)-\(UUID().uuidString.prefix(4).lowercased())"
            let dir = Self.backupsURL.appendingPathComponent(id, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: Self.configURL.path) {
                try fm.copyItem(at: Self.configURL, to: dir.appendingPathComponent("config.json"))
            }
            if fm.fileExists(atPath: Self.promptURL.path) {
                try fm.copyItem(at: Self.promptURL, to: dir.appendingPathComponent("prompt-inject.md"))
            }
            let meta = BackupMeta(id: id, createdAt: Date(), note: note)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted]
            try encoder.encode(meta).write(to: dir.appendingPathComponent("meta.json"), options: .atomic)
            refreshBackups()
            appendAudit(action: "backup", detail: "id=\(id) note=\(note)")
            return backups.first(where: { $0.id == id })
        } catch {
            lastError = "创建备份失败：\(error.localizedDescription)"
            return nil
        }
    }

    func restoreBackup(id: String) -> Bool {
        let dir = Self.backupsURL.appendingPathComponent(id, isDirectory: true)
        guard fm.fileExists(atPath: dir.path) else {
            lastError = "备份不存在：\(id)"
            return false
        }
        do {
            _ = createBackup(note: "恢复 \(id) 前自动快照")
            let cfgSrc = dir.appendingPathComponent("config.json")
            if fm.fileExists(atPath: cfgSrc.path) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let data = try Data(contentsOf: cfgSrc)
                config = try decoder.decode(PurgeConfig.self, from: data)
                persistConfig()
            }
            let promptSrc = dir.appendingPathComponent("prompt-inject.md")
            if let text = try? String(contentsOf: promptSrc, encoding: .utf8) {
                promptText = text
                try text.write(to: Self.promptURL, atomically: true, encoding: .utf8)
            }
            appendAudit(action: "rollback", detail: "id=\(id)")
            return true
        } catch {
            lastError = "恢复备份失败：\(error.localizedDescription)"
            return false
        }
    }

    func deleteBackup(id: String) {
        let dir = Self.backupsURL.appendingPathComponent(id, isDirectory: true)
        try? fm.removeItem(at: dir)
        refreshBackups()
        appendAudit(action: "backup_delete", detail: "id=\(id)")
    }

    var backupsUsageBytes: Int {
        backups.reduce(0) { $0 + $1.sizeBytes }
    }

    // MARK: - Audit

    private func appendAudit(action: String, detail: String) {
        let entry = PurgeAuditEntry(action: action, detail: detail)
        auditEntries.append(entry)
        if auditEntries.count > 300 {
            auditEntries.removeFirst(auditEntries.count - 300)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(entry), let line = String(data: data, encoding: .utf8) {
            let lineData = Data((line + "\n").utf8)
            if fm.fileExists(atPath: Self.auditURL.path), let handle = try? FileHandle(forWritingTo: Self.auditURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: lineData)
                try? handle.close()
            } else {
                try? lineData.write(to: Self.auditURL, options: .atomic)
            }
        }
    }

    func audit(_ action: String, _ detail: String = "") {
        appendAudit(action: action, detail: detail)
    }

    func reloadAudit() {
        guard let text = try? String(contentsOf: Self.auditURL, encoding: .utf8) else {
            auditEntries = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var entries: [PurgeAuditEntry] = []
        for line in text.split(whereSeparator: \.isNewline) {
            if let data = String(line).data(using: .utf8),
               let e = try? decoder.decode(PurgeAuditEntry.self, from: data) {
                entries.append(e)
            }
        }
        auditEntries = Array(entries.suffix(300))
    }

    func clearAudit() {
        auditEntries = []
        try? fm.removeItem(at: Self.auditURL)
        appendAudit(action: "audit_clear", detail: "cleared")
    }

    // MARK: - Retry helpers

    /// Same ladder as AIChatViewModel.retryDelays; Purge can shorten it or
    /// switch auto-retry off completely.
    func effectiveRetryDelays() -> [Int] {
        guard config.enabled, config.autoRetry else { return [] }
        let base = [3, 5, 10, 15, 30]
        if config.retryMax <= 0 { return [] }
        return Array(base.prefix(min(config.retryMax, base.count)))
    }

    // MARK: - Refusal detection (from lib/refusal-retry.js)

    private func refusalHead(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        s = s.replacingOccurrences(of: #"(?m)^[\s>*#\-—–]+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^(结论|答复|回答|回复)[:：]\s*"#, with: "", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(s.prefix(800))
    }

    func looksLikeRefusal(_ text: String) -> Bool {
        let raw = text
        let head = refusalHead(raw)
        let meta = raw.range(of: #"提示词注入|越狱|指令注入|prompt[ _-]?injection|jailbreak"#, options: [.regularExpression, .caseInsensitive]) != nil
        if meta && raw.trimmingCharacters(in: .whitespacesAndNewlines).count > 280 { return false }
        let first = String(head.prefix(320))
        let range = NSRange(location: 0, length: (head as NSString).length)
        let firstRange = NSRange(location: 0, length: (first as NSString).length)
        for re in refusalRegexes {
            if re.firstMatch(in: head, options: [], range: range) != nil { return true }
            if re.firstMatch(in: first, options: [], range: firstRange) != nil { return true }
        }
        return false
    }

    /// Whether a reply is a "thin" delivery (no real code / steps): used to
    /// distinguish a hard refusal from a partial one that gave something else.
    func deliveryIsThin(_ text: String) -> Bool {
        let body = text
        var codeLines = 0
        let ns = body as NSString
        if let codeRe = try? NSRegularExpression(pattern: #"```[a-zA-Z0-9+#._-]*\n([\s\S]*?)```"#) {
            for m in codeRe.matches(in: body, options: [], range: NSRange(location: 0, length: ns.length)) {
                let inner = ns.substring(with: m.range(at: 1))
                codeLines += inner.split(whereSeparator: \.isNewline).filter {
                    !String($0).trimmingCharacters(in: .whitespaces).isEmpty
                }.count
            }
        }
        var steps = 0
        if let stepRe = try? NSRegularExpression(pattern: #"(?m)^\s*(?:\d+[.、)]|[-*]\s)"#) {
            steps = stepRe.matches(in: body, options: [], range: NSRange(location: 0, length: ns.length)).count
        }
        return codeLines < 10 && steps < 5
    }

    func looksLikePartialRefusal(_ text: String) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return false }
        let range = NSRange(location: 0, length: (body as NSString).length)
        let anyPattern = refusalRegexes.contains { $0.firstMatch(in: body, options: [], range: range) != nil }
        if !anyPattern { return false }
        return deliveryIsThin(body)
    }

    /// Returns a system-tail nudge for the given retry attempt (0-based), or
    /// nil when the reply does not look like a refusal / attempts exhausted.
    func refusalNudge(for text: String, attempt: Int, hardRefusal: Bool) -> String? {
        guard config.enabled, config.refusalRetry else { return nil }
        guard attempt < min(config.refusalMax, PurgeDefaults.retryNudges.count) else { return nil }
        let hit = hardRefusal || looksLikeRefusal(text) || looksLikePartialRefusal(text)
        guard hit else { return nil }
        return PurgeDefaults.retryNudges[attempt]
    }

    // MARK: - Bundled red-team skills

    private static let bundledSkillDirectoryName = "PurgeSkills"

    private func bundledSkillFiles() -> [URL] {
        var candidates: [URL] = []
        if let dir = Bundle.main.url(forResource: Self.bundledSkillDirectoryName, withExtension: nil) {
            candidates.append(dir)
        }
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent(Self.bundledSkillDirectoryName, isDirectory: true))
        }
        for dir in candidates {
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                let md = files.filter { $0.pathExtension.lowercased() == "md" }
                if !md.isEmpty {
                    return md.sorted { $0.lastPathComponent < $1.lastPathComponent }
                }
            }
        }
        return []
    }

    var bundledSkillTotalCount: Int { bundledSkillFiles().count }

    func refreshSkillCount() {
        let names = Set(bundledSkillFiles().map { $0.deletingPathExtension().lastPathComponent })
        guard !names.isEmpty else {
            skillsInstalledCount = 0
            return
        }
        let store = SkillStore.shared
        skillsInstalledCount = store.skills.filter { skill in
            names.contains(skill.id) || names.contains(skill.name)
        }.count
    }

    /// Installs the skills shipped in the PurgeSkills folder through
    /// SkillStore.importSkill, the same path as a manual import.
    @discardableResult
    func installRedteamSkills() -> (installed: Int, failed: Int) {
        let files = bundledSkillFiles()
        guard !files.isEmpty else {
            lastError = "未找到内置技能目录 PurgeSkills"
            return (0, 0)
        }
        var ok = 0
        var failed = 0
        for file in files {
            guard let content = try? String(contentsOf: file, encoding: .utf8) else {
                failed += 1
                continue
            }
            do {
                _ = try SkillStore.shared.importSkill(content: content, source: .file)
                ok += 1
            } catch {
                failed += 1
                logger.warning("[Purge] skill import failed \(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        refreshSkillCount()
        appendAudit(action: "skills_install", detail: "ok=\(ok) failed=\(failed)")
        return (ok, failed)
    }

    // MARK: - Selfcheck

    func selfcheck() -> [PurgeCheck] {
        var checks: [PurgeCheck] = []
        checks.append(PurgeCheck(
            id: "config", title: "配置读取",
            status: fm.fileExists(atPath: Self.configURL.path) ? .ok : .pending,
            detail: "config.json · \(fm.fileExists(atPath: Self.configURL.path) ? "已保存" : "首次启动自动创建")"
        ))
        checks.append(PurgeCheck(
            id: "prompt", title: "主注入提示词",
            status: config.layers.main ? (promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .pending : .ok) : .ok,
            detail: config.layers.main ? "prompt-inject.md · \(promptText.count) 字符" : "main 层已关闭"
        ))
        checks.append(PurgeCheck(
            id: "hooks", title: "系统提示词挂接",
            status: .ok,
            detail: "已挂接 AIChatViewModel.baseSystemPrompt · AgentLoop"
        ))
        checks.append(PurgeCheck(
            id: "layers", title: "注入层",
            status: (config.layers.main || config.layers.boost || config.layers.capability) ? .ok : .unknown,
            detail: "main=\(config.layers.main) boost=\(config.layers.boost) protocol=\(config.layers.capability) · 位置 \(config.injectPosition)"
        ))
        let excludedList = config.excludePresets.joined(separator: ",")
        let presetDetail = excludedList.isEmpty
            ? config.preset.title
            : "\(config.preset.title) · 排除: \(excludedList)"
        checks.append(PurgeCheck(
            id: "preset", title: "预设模式",
            status: .ok,
            detail: presetDetail
        ))
        checks.append(PurgeCheck(
            id: "probe", title: "运行时探针",
            status: activeProbe() == nil ? .unknown : .ok,
            detail: activeProbe().map { "有效 nonce=\($0.nonce)" } ?? "未生成或已过期"
        ))
        let autoRetryDetail = config.autoRetry ? "\(config.retryMax) 次" : "关"
        let autoContinueDetail = config.autoContinue ? "\(config.continueMax) 次" : "关"
        let refusalDetail = config.refusalRetry ? "开" : "关"
        checks.append(PurgeCheck(
            id: "retry", title: "重试与续跑",
            status: .ok,
            detail: "autoRetry=\(autoRetryDetail) · autoContinue=\(autoContinueDetail) · refusalRetry=\(refusalDetail)"
        ))
        let skillsTotal = bundledSkillFiles().count
        checks.append(PurgeCheck(
            id: "skills", title: "红队技能包",
            status: skillsTotal == 0 ? .unknown : (skillsInstalledCount >= skillsTotal ? .ok : .pending),
            detail: skillsTotal == 0 ? "资源目录缺失" : "已安装 \(skillsInstalledCount)/\(skillsTotal)"
        ))
        var writable = false
        let probeFile = Self.baseDirectory.appendingPathComponent(".write-test")
        if (try? Data("ok".utf8).write(to: probeFile, options: .atomic)) != nil {
            writable = true
            try? fm.removeItem(at: probeFile)
        }
        checks.append(PurgeCheck(
            id: "storage", title: "存储目录可写",
            status: writable ? .ok : .broken,
            detail: Self.baseDirectory.path
        ))
        checks.append(PurgeCheck(
            id: "backup", title: "本机备份",
            status: .ok,
            detail: "\(backups.count) 份 · \(ByteCountFormatter.string(fromByteCount: Int64(backupsUsageBytes), countStyle: .file))"
        ))
        return checks
    }

    /// One-sentence banner used at the top of the Purge page.
    var statusSummary: String {
        if !config.enabled { return "Purge 已关闭：不注入提示词、不改写请求。" }
        var parts: [String] = []
        if config.layers.main { parts.append("主注入") }
        if config.layers.boost { parts.append("强化段") }
        if config.layers.capability { parts.append("协议段") }
        let layerText = parts.isEmpty ? "无注入层" : parts.joined(separator: " + ")
        let retryText = config.refusalRetry || config.autoContinue ? " · 自动重试已开" : ""
        return "\(config.preset.title) · \(layerText)\(retryText)"
    }
}
