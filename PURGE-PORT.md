# Purge（dsh-purge 移植到 OpenMinis）

OpenMinis 的 Purge 功能移植自 [kingcharleslzy-ai/dsh-purge](https://github.com/kingcharleslzy-ai/dsh-purge) Community 1.8.9（MIT）。入口在 **设置 → Agent Runtime → Purge**。

## 已移植功能

| dsh-purge | OpenMinis 实现 |
| --- | --- |
| 提示词注入（`prompt-inject.md`） | `src/ios/Purge/PurgeStore.swift` + `AIChatViewModel+SystemPrompt.swift` 的 `baseSystemPrompt` 挂接，每轮请求实时重建 |
| 三层注入（main / boost / protocol） | `PurgeConfig.layers`，对应 `layers.main` / `layers.boost` / `layers.protocol` |
| 注入位置 head / tail / both | `PurgeConfig.injectPosition` |
| `excludePresets` / `excludeSessions` | 预设模式（标准 / 无限制 / 红队 / 子代理）与按会话 ID 排除 |
| `unrestricted` / `redteam` 预设人设 | `PurgeDefaults` 中的内置人设，按模式选择 |
| autoRetry / retryMax | `AIChatViewModel+Fallback.swift` 的自动重试阶梯按配置截短/关闭 |
| autoContinue | `PurgeAgentSupport.swift`：断流 / max_tokens 后自动调用 `resume()`，次数可配 |
| refusalRetry（拒绝检测 + 升级 nudge） | `AIChatViewModel+AgentLoop.swift`：命中推脱/半推脱时撤回未提交回复，向系统提示词尾部追加 nudge 重发 |
| 运行时探针 | 30 分钟有效的 `probe.json`，回复中回显 `[purge-xxxxxxxx]` 即链路通 |
| 备份 / 回滚 | `Application Support/Purge/backups/<id>/`（config.json + prompt-inject.md + meta.json） |
| 审计日志 | `audit.jsonl` + 「最近动作」页面 |
| 逐层状态自检 | 「逐层状态自检」页面（ok / pending / unknown / broken） |
| 红队技能包 | `src/ios/PurgeSkills/*.md`（23 个技能），一键导入 Minis 技能库 |
| 面板 UI | `PurgeSettingsView.swift`：状态、提示词编辑、预设、排除、重试、探针、技能包、维护 |

配置与文件保存在 `Application Support/Purge/`：`config.json`、`prompt-inject.md`、`probe.json`、`audit.jsonl`、`backups/`。

## 与上游的差异

- 上游 73 条宿主源码补丁在这里对应为 iOS 应用内的运行钩子（系统提示词、重试、拒绝重试），不修改宿主二进制。
- 上游 26k 字符的加密默认提示词未随包分发，首次启动写入一份中性、可直接编辑的默认提示词（`prompt-inject.md`）。
- 红队模式的 SQLite 资产库 / 红队工具面（`redteam_*` 工具）未移植；红队技能包与指挥人设已移植。
- 更新检查 / 安装器 / 会话回退等桌面端专属能力不适用。

## 构建

`.github/workflows/ios-ipa.yml` 使用 `macos-26-intel`（Xcode 26.6）两个 job：

1. `deps`：构建 LAME / FFmpeg / iSH / rootfs / Rclone，产物走 actions/cache。
2. `build`：恢复缓存，`xcodebuild` Release 未签名构建并打包 `Payload/Minis.app` 为 IPA。

Intel 宿主上原生 `fakefsify` 不可用（iSH 的 arm64 gadgets 只匹配 aarch64 宿主），rootfs 步骤失败时会从 OpenMinis 上游 release IPA 提取 `alpine-rootfs.zip` 作为回退。上游源码里的 iOS 27 SDK 接口（`reservedRegions`、`visibilityPriority`、`verticalBarEdge`）在 Xcode 26 工具链下用兼容回退分支编译。

## 闪退修复与 1.17 版本标记

- 修复：部分签名方式没有 App Groups 权限时，`containerURL(forSecurityApplicationGroupIdentifier:)` 返回 nil，1.16 源码里的强制解包会让 App 启动即崩。现在 `AppDirectories.appGroupContainer` 与 `MinisApp.migrateSharedDirToAppGroup` 会回退到沙盒 `Library/AppGroup`。
- 构建同时产出 `basic`（删掉 `PlugIns` 扩展，推荐自签/免费 Apple ID）与 `full`（含小组件、分享、文件 Provider）两个未签名 IPA。
- 版本号通过 `MARKETING_VERSION=1.17 CURRENT_PROJECT_VERSION=16` 对齐最新发行号。注意：上游公开 GitHub 源码（main 91901db）仍标记 1.16，1.17 beta 的源码提交尚未推送；本次功能仍基于公开源码。
