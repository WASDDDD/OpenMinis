//
//  PurgeSettingsView.swift
//  Minis - Purge
//
//  The Purge settings page (ported from dsh-purge Community's left-sidebar
//  panel): status, prompt layers, presets, excludes, retries, probe, skills
//  pack and maintenance entries.
//

import SwiftUI
import UIKit

struct PurgeSettingsView: View {
    @ObservedObject private var store = PurgeStore.shared
    @State private var copiedProbe = false
    @State private var skillResult: String?

    var body: some View {
        Form {
            statusSection
            injectionSection
            excludeSection
            retrySection
            probeSection
            skillSection
            maintenanceSection
            aboutSection
        }
        .navigationTitle("Purge")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.refreshBackups(); store.refreshSkillCount() }
    }

    // MARK: - Bindings

    private func bind<T>(_ keyPath: WritableKeyPath<PurgeConfig, T>) -> Binding<T> {
        Binding(
            get: { store.config[keyPath: keyPath] },
            set: { newValue in
                store.updateConfig(auditAction: "setting") { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    private var sessionExcludeBinding: Binding<String> {
        Binding(
            get: { store.config.excludeSessions.joined(separator: ", ") },
            set: { raw in
                let ids = raw.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" || $0 == " " })
                    .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                store.updateConfig { $0.excludeSessions = ids }
            }
        )
    }

    private func isExcluded(_ key: String) -> Binding<Bool> {
        Binding(
            get: { store.config.excludePresets.contains(key) },
            set: { on in
                store.updateConfig(auditAction: "setting") { cfg in
                    cfg.excludePresets.removeAll { $0 == key }
                    if on { cfg.excludePresets.append(key) }
                }
            }
        )
    }

    // MARK: - Sections

    private var statusSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.config.enabled ? "Purge 已启用" : "Purge 已关闭")
                        .font(.headline)
                    Text(store.statusSummary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: bind(\.enabled))
                    .labelsHidden()
            }
            NavigationLink {
                PurgeDiagnosticsView()
            } label: {
                Label("逐层状态自检", systemImage: "checklist")
            }
        } header: {
            Text("状态")
        } footer: {
            Text("dsh-purge Community 1.8.9 移植。总开关关闭后不注入提示词、不改写请求；提示词注入每轮请求实时重建。")
        }
    }

    private var injectionSection: some View {
        Section {
            Picker("预设模式", selection: bind(\.preset)) {
                ForEach(PurgePresetMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Text(store.config.preset.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
            NavigationLink {
                PurgePromptEditorView()
            } label: {
                HStack {
                    Label("主注入提示词", systemImage: "text.alignleft")
                    Spacer()
                    Text("\(store.promptText.count) 字符")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Picker("注入位置", selection: bind(\.injectPosition)) {
                Text("头部 head").tag("head")
                Text("尾部 tail").tag("tail")
                Text("两头 both").tag("both")
            }
            Toggle("主注入层（prompt-inject.md）", isOn: bind(\.layers.main))
            Toggle("能力协议层（先查 skill / MCP）", isOn: bind(\.layers.capability))
            Toggle("尾部强化层（boost）", isOn: bind(\.layers.boost))
        } header: {
            Text("提示词注入")
        } footer: {
            Text("三层可分别关闭，与 dsh-purge 的 layers.main / layers.protocol / layers.boost 对应。注入位置只影响主注入段：head 放在系统提示词最前，tail 放在最后，both 两头都放。")
        }
    }

    private var excludeSection: some View {
        Section {
            Toggle("标准模式排除注入", isOn: isExcluded(PurgePresetMode.standard.rawValue))
            Toggle("无限制模式排除注入", isOn: isExcluded(PurgePresetMode.unrestricted.rawValue))
            Toggle("红队模式排除注入", isOn: isExcluded(PurgePresetMode.redteam.rawValue))
            Toggle("子代理（helper）排除注入", isOn: isExcluded("helper"))
            TextField("排除的会话 ID（逗号分隔）", text: sessionExcludeBinding)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("按预设 / 会话排除")
        } footer: {
            Text("对应 dsh-purge 的 excludePresets 与 excludeSessions：命中的预设或会话三层全部不注入，不影响全局其他会话。")
        }
    }

    private var retrySection: some View {
        Section {
            Toggle("自动重试请求错误", isOn: bind(\.autoRetry))
            if store.config.autoRetry {
                Stepper("最多重试 \(store.config.retryMax) 次", value: bind(\.retryMax), in: 0...10)
            }
            Toggle("断流 / 截断后自动续跑", isOn: bind(\.autoContinue))
            if store.config.autoContinue {
                Stepper("最多续跑 \(store.config.continueMax) 次", value: bind(\.continueMax), in: 1...10)
            }
            Toggle("识别到拒绝时自动重试", isOn: bind(\.refusalRetry))
            if store.config.refusalRetry {
                Stepper("最多拒绝重试 \(store.config.refusalMax) 次", value: bind(\.refusalMax), in: 1...3)
            }
        } header: {
            Text("重试与续跑")
        } footer: {
            Text("自动重试对应 autoRetry / retryMax（3/5/10/15/30 秒阶梯，按次数截短）。自动续跑对应 autoContinue：在流无终止原因或 max_tokens 截断后自动点一次 Resume。拒绝重试对应 refusalRetry：回复命中推脱句式或半推脱时，在系统提示词尾部追加升级 nudge 后在同一条消息里重发。")
        }
    }

    private var probeSection: some View {
        Section {
            if let active = store.activeProbe() {
                VStack(alignment: .leading, spacing: 6) {
                    Text("探针有效 · nonce \(active.nonce)")
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                    Text(PurgeStore.probeMessageText(active.nonce))
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                    HStack {
                        Button(copiedProbe ? "已复制" : "复制探针消息") {
                            UIPasteboard.general.string = PurgeStore.probeMessageText(active.nonce)
                            copiedProbe = true
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        Button("清除探针", role: .destructive) { store.clearProbe(); copiedProbe = false }
                    }
                }
            }
            Button {
                _ = store.createProbe()
                copiedProbe = false
            } label: {
                Label("生成运行时探针（30 分钟有效）", systemImage: "antenna.radiowaves.left.and.right")
            }
        } header: {
            Text("运行时探针")
        } footer: {
            Text("探针会在系统提示词尾部追加一段回显指令。把上面的消息发给任意会话，模型回复中出现 [purge-xxxxxxxx] 即证明注入链路到达模型。")
        }
    }

    private var skillSection: some View {
        Section {
            HStack {
                Label("内置红队技能", systemImage: "shield.lefthalf.filled")
                Spacer()
                Text("\(store.skillsInstalledCount) / \(store.bundledSkillTotalCount)")
                    .foregroundStyle(.secondary)
            }
            Button {
                let result = store.installRedteamSkills()
                if let err = store.lastError, result.installed == 0, result.failed == 0 {
                    skillResult = err
                } else {
                    skillResult = "已安装 \(result.installed) 个技能，失败 \(result.failed) 个。可在「设置 → 技能」中查看与开关。"
                }
                store.lastError = nil
            } label: {
                Label("安装 / 更新内置红队技能包", systemImage: "square.and.arrow.down")
            }
            if let result = skillResult {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("技能包")
        } footer: {
            Text("来自 dsh-purge 的红队技能（信息收集、资产梳理、漏洞发现、漏洞利用、内网渗透等）。仅用于你拥有或已获授权的环境；安装后写入 Minis 技能库并可单独开关。")
        }
    }

    private var maintenanceSection: some View {
        Section {
            NavigationLink {
                PurgeBackupsView()
            } label: {
                HStack {
                    Label("本机备份与回滚", systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Text("\(store.backups.count) 份")
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                PurgeAuditView()
            } label: {
                HStack {
                    Label("最近动作（审计）", systemImage: "list.bullet.rectangle")
                    Spacer()
                    Text("\(store.auditEntries.count) 条")
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                store.reloadAudit()
                store.refreshBackups()
                store.refreshSkillCount()
            } label: {
                Label("刷新状态", systemImage: "arrow.clockwise")
            }
        } header: {
            Text("维护")
        } footer: {
            if let err = store.lastError {
                Text(err).foregroundStyle(.red)
            }
        }
    }

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("移植自") {
                Text("dsh-purge Community 1.8.9")
                    .foregroundStyle(.secondary)
            }
            LabeledContent("数据目录") {
                Text("Application Support/Purge")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Prompt editor

struct PurgePromptEditorView: View {
    @ObservedObject private var store = PurgeStore.shared
    @State private var text: String = ""
    @State private var loaded = false
    @State private var showResetConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $text)
                .font(.system(size: 13, design: .monospaced))
                .padding(8)
                .onAppear {
                    if !loaded {
                        text = store.promptText
                        loaded = true
                    }
                }
            HStack {
                Text("\(text.count) 字符")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重置为默认") { showResetConfirm = true }
                    .buttonStyle(.bordered)
                Button("保存") {
                    store.setPrompt(text)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .navigationTitle("主注入提示词")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("重置为默认提示词？当前内容会先自动创建一份备份。", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("重置为默认", role: .destructive) {
                store.resetPromptToDefault()
                text = store.promptText
            }
            Button("取消", role: .cancel) {}
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("保存") { store.setPrompt(text) }
            }
        }
        .onDisappear {
            if text != store.promptText { store.setPrompt(text) }
        }
    }
}

// MARK: - Backups

struct PurgeBackupsView: View {
    @ObservedObject private var store = PurgeStore.shared
    @State private var newNote = ""
    @State private var showNewBackup = false
    @State private var restoreTarget: PurgeBackupInfo?
    @State private var showRestoreConfirm = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        List {
            Section {
                if store.backups.isEmpty {
                    Text("还没有备份。点右上角 + 创建一份。")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.backups) { b in
                    Button {
                        restoreTarget = b
                        showRestoreConfirm = true
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(b.note.isEmpty ? b.id : b.note)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text("\(Self.dateFormatter.string(from: b.createdAt)) · \(b.sizeLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { idx in
                    let ids = idx.compactMap { $0 < store.backups.count ? store.backups[$0].id : nil }
                    for id in ids { store.deleteBackup(id: id) }
                }
            } footer: {
                Text("每份备份包含 config.json 与 prompt-inject.md。回滚前会自动再快照当前状态；共占用 \(ByteCountFormatter.string(fromByteCount: Int64(store.backupsUsageBytes), countStyle: .file))。点一条备份即可回滚。")
            }
        }
        .navigationTitle("本机备份与回滚")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    newNote = ""
                    showNewBackup = true
                } label: { Image(systemName: "plus") }
            }
        }
        .alert("新建备份", isPresented: $showNewBackup) {
            TextField("备注（可选）", text: $newNote)
            Button("创建") { store.createBackup(note: newNote) }
            Button("取消", role: .cancel) {}
        }
        .alert("回滚到这份备份？", isPresented: $showRestoreConfirm) {
            Button("回滚", role: .destructive) {
                if let t = restoreTarget { _ = store.restoreBackup(id: t.id) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            if let target = restoreTarget, !target.note.isEmpty {
                Text(target.note)
            } else {
                Text("当前状态会先自动快照。")
            }
        }
        .onAppear { store.refreshBackups() }
    }
}

// MARK: - Audit

struct PurgeAuditView: View {
    @ObservedObject private var store = PurgeStore.shared
    @State private var showClearConfirm = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        List {
            if store.auditEntries.isEmpty {
                Text("暂无动作记录。")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.auditEntries.reversed()) { e in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(e.action)
                            .font(.caption.monospaced())
                            .foregroundStyle(.blue)
                        Spacer()
                        Text(Self.dateFormatter.string(from: e.at))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !e.detail.isEmpty {
                        Text(e.detail)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        .navigationTitle("最近动作")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("清空") { showClearConfirm = true }
            }
        }
        .confirmationDialog("清空审计日志？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) { store.clearAudit() }
            Button("取消", role: .cancel) {}
        }
        .onAppear { store.reloadAudit() }
    }
}

// MARK: - Diagnostics (selfcheck)

struct PurgeDiagnosticsView: View {
    @ObservedObject private var store = PurgeStore.shared
    @State private var checks: [PurgeCheck] = []

    var body: some View {
        List {
            Section {
                ForEach(checks) { c in
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(color(for: c.status))
                            .frame(width: 9, height: 9)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(c.title)
                                Spacer()
                                Text(c.status.label)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(color(for: c.status))
                            }
                            Text(c.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("状态语义：ok 已确认 / pending 待应用 / unknown 证据不足 / broken 故障。每次进入本页重新计算。")
            }
        }
        .navigationTitle("逐层状态自检")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    checks = store.selfcheck()
                } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .onAppear { checks = store.selfcheck() }
    }

    private func color(for status: PurgeCheckStatus) -> Color {
        switch status {
        case .ok: return .green
        case .pending: return .orange
        case .unknown: return .yellow
        case .broken: return .red
        }
    }
}
