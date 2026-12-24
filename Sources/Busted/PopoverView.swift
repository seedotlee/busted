import BustedCore
import SwiftUI

private enum FeedTab: String, CaseIterable, Identifiable {
    case changes = "变更动态", assets = "Skill 资产"
    var id: Self { self }
}

struct PopoverView: View {
    @ObservedObject var model: AppModel
    @State private var tab = FeedTab.changes
    @State private var query = ""
    @State private var source: String?
    @State private var kind: ChangeKind?
    @State private var issuesOnly = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.permission == .denied {
                Button(action: model.openSystemNotifications) {
                    Label("系统通知已关闭，可在设置中开启", systemImage: "bell.slash")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain).foregroundStyle(.orange).padding(.horizontal, 15).padding(.bottom, 9)
            }
            if let warning = (model.state.diagnostics.first ?? model.noticeError) {
                Label(warning, systemImage: "exclamationmark.circle")
                    .font(.caption).lineLimit(2).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 15).padding(.bottom, 8)
            }
            stats
            filters
            Divider()
            if tab == .changes { changes } else { assets }
            Divider()
            if let operation = model.activityOperation {
                activityStatus(operation)
                Divider()
            }
            footer
        }
        .frame(width: 410, height: 550)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "scope").font(.system(size: 20, weight: .medium)).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 1) {
                Text("Busted").font(.system(size: 18, weight: .semibold))
                Text(model.statusLabel).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            pauseMenu
            Button { model.readAll() } label: { Image(systemName: "checkmark.circle") }
                .disabled(model.unread == 0).help("全部标为已读").accessibilityLabel("全部标为已读")
            Button { model.onPreferences?() } label: { Image(systemName: "gearshape") }
                .help("设置").accessibilityLabel("设置")
        }
        .padding(.horizontal, 15).padding(.vertical, 12)
    }

    private var pauseMenu: some View {
        Menu(model.paused ? "恢复" : "暂停") {
            if model.paused { Button("立即恢复", action: model.resume); Divider() }
            Button("15 分钟") { model.pause(minutes: 15) }
            Button("1 小时") { model.pause(minutes: 60) }
            Button("至明天 9:00") { model.pause(tomorrow: true) }
            Button("直到手动恢复") { model.pause() }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help(model.settings.pauseStops ? "暂停时停止监听" : "静音时继续记录")
    }

    private var stats: some View {
        HStack(spacing: 15) {
            metric("监控目录", model.activeSources)
            metric("Skill（去重）", model.state.snapshot.skills.count)
            Spacer()
            Button {
                tab = .assets; issuesOnly.toggle()
            } label: { metric("软链异常", model.state.snapshot.issues.count, color: model.state.snapshot.issues.isEmpty ? .secondary : .orange) }
            .buttonStyle(.plain).help("筛选软链异常")
        }
        .padding(.vertical, 7).padding(.horizontal, 15)
        .background(.quaternary.opacity(0.6))
    }

    private func metric(_ label: String, _ count: Int, color: Color = .secondary) -> some View {
        HStack(spacing: 4) {
            Text("\(count)").font(.subheadline.weight(.semibold)).monospacedDigit()
            Text(label).foregroundStyle(color).font(.caption)
        }
    }

    private var filters: some View {
        VStack(spacing: 8) {
            Picker("视图", selection: $tab) {
                Text(model.unread > 0 ? "变更动态 (\(model.unread))" : "变更动态").tag(FeedTab.changes)
                Text("Skill 资产").tag(FeedTab.assets)
            }
            .pickerStyle(.segmented).labelsHidden()
            HStack(spacing: 8) {
                TextField(tab == .changes ? "搜索名称、路径或文件" : "搜索 Skill", text: $query)
                    .textFieldStyle(.roundedBorder)
                Menu {
                    Section("来源") {
                        Picker("来源", selection: $source) {
                            Text("全部来源").tag(nil as String?)
                            ForEach(model.sources, id: \.self) { Text($0).tag(Optional($0)) }
                        }.pickerStyle(.inline).labelsHidden()
                    }
                    if tab == .changes {
                        Section("变更类型") {
                            Picker("变更类型", selection: $kind) {
                                Text("全部变更").tag(nil as ChangeKind?)
                                ForEach(ChangeKind.allCases) { Text($0.label).tag(Optional($0)) }
                            }.pickerStyle(.inline).labelsHidden()
                        }
                    } else { Toggle("仅看异常", isOn: $issuesOnly) }
                } label: {
                    Label("筛选", systemImage: (source != nil || (tab == .changes ? kind != nil : issuesOnly)) ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .labelStyle(.iconOnly)
                }.menuStyle(.borderlessButton).fixedSize()
            }
        }.padding(.horizontal, 13).padding(.vertical, 9)
    }

    private func matches(_ values: [String]) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || values.contains { $0.localizedStandardContains(trimmed) }
    }
    private var visibleChanges: [Change] {
        model.state.history.filter { change in
            (source == nil || change.agents.contains(source ?? "")) && (kind == nil || kind == change.kind)
            && matches([change.name, change.path] + change.files.map(\.path))
        }
    }
    private var changes: some View {
        let rows = visibleChanges
        return Group {
            if rows.isEmpty {
                ContentUnavailableView(model.state.history.isEmpty ? "还没有变更" : "没有符合条件的变更",
                                       systemImage: "clock.arrow.circlepath",
                                       description: Text(model.state.history.isEmpty ? "Busted 会在这里保留 Skill 变更。" : "试试其他关键词，或清除筛选条件。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            FeedRow(model: model, change: row)
                            Divider().padding(.leading, 28)
                        }
                    }
                }
            }
        }
    }
    private var assets: some View {
        let skills = model.state.snapshot.skills.values.filter { (source == nil || $0.agents.contains(source ?? "")) && matches([$0.name, $0.path, $0.summary]) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let issues = model.state.snapshot.issues.values.filter { (source == nil || $0.mount.label == source) && matches([$0.id, $0.destination]) }.sorted { $0.id < $1.id }
        return Group {
            if issues.isEmpty && (issuesOnly || skills.isEmpty) {
                ContentUnavailableView(issuesOnly ? "没有匹配的软链异常" : "没有匹配的 Skill", systemImage: issuesOnly ? "checkmark.shield" : "square.stack.3d.up", description: Text(issuesOnly ? "有效的挂载会出现在 Skill 资产中。" : "可在设置中添加监控目录。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(issues) { issue in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 6) {
                                    PathText(issue.id)
                                    if !issue.destination.isEmpty { PathText(issue.destination) }
                                    Button("在 Finder 中显示") { FileActions.reveal(issue.id) }
                                }.padding(.vertical, 6)
                            } label: {
                                Label((issue.id as NSString).lastPathComponent + " · " + issue.mount.label, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                            }.padding(10)
                            Divider()
                        }
                        if !issuesOnly {
                            ForEach(skills) { skill in
                                AssetRow(model: model, skill: skill).padding(.horizontal, 12).padding(.vertical, 8)
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
    private func activityStatus(_ operation: ActivityOperation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch operation {
            case .checking:
                HStack {
                    operationProgress("正在检查 Skill…")
                    Spacer()
                    Button("取消", action: model.cancelActivityOperation)
                }
            case .confirm(let command):
                switch command {
                case .clearHistory:
                    Text("清空全部历史记录？").font(.subheadline.weight(.semibold))
                    Text("删除保存的事件与 Diff，不影响 Skill 文件或扫描基线。").foregroundStyle(.secondary)
                case .files(let action, let preview):
                    Text("\(action.title)：\(action.change.name)？").font(.subheadline.weight(.semibold))
                    switch action {
                    case .remove: Text("将下方目录移到废纸篓。历史记录会保留。").foregroundStyle(.secondary)
                    case .restore: Text("只还原下方列出的 \(preview.files.count) 个文件。被替换或撤走的文件会移到废纸篓。").foregroundStyle(.secondary)
                    }
                    ViewThatFits(in: .vertical) {
                        actionPaths(action, preview: preview)
                        ScrollView { actionPaths(action, preview: preview) }
                    }
                    .frame(maxHeight: 108)
                }
                HStack {
                    Spacer()
                    Button("取消", action: model.cancelActivityOperation).keyboardShortcut(.cancelAction)
                    Button(command.title, role: .destructive, action: model.confirmActivityOperation)
                }
            case .running(let command):
                operationProgress(command.progress)
            case .feedback(let message, let isError):
                HStack(alignment: .top) {
                    Label(message, systemImage: isError ? "exclamationmark.circle" : "checkmark.circle")
                        .foregroundStyle(isError ? Color.orange : Color.secondary)
                        .textSelection(.enabled)
                    Spacer()
                    Button(action: model.cancelActivityOperation) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).accessibilityLabel("关闭操作提示")
                }
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13).padding(.vertical, 9)
        .background(.quaternary.opacity(0.6))
    }

    private func operationProgress(_ message: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(message)
        }
    }

    private func actionPaths(_ action: ChangeAction, preview: ChangeActionPreview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            PathText(preview.path)
            if case .restore = action {
                ForEach(action.change.files) { file in
                    let verb = file.before == nil ? "撤走新增" : file.after == nil ? "恢复删除" : "恢复内容"
                    PathText("\(verb)  \(file.path)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack {
            HStack(spacing: 0) {
                Text("最近对账：").foregroundStyle(.secondary)
                if let last = model.state.lastScan { Text(last, style: .relative) }
                else { Text("尚未完成") }
            }
            Spacer()
            if tab == .changes {
                Button("清空历史…", action: model.requestClearActivity)
                    .disabled(model.state.history.isEmpty || model.activityActionBusy)
            }
            Button("重新扫描", action: model.rescan).disabled(model.stopped)
            Button("退出") { NSApp.terminate(nil) }
        }
        .font(.caption).padding(.horizontal, 13).padding(.vertical, 8)
    }
}

private struct FeedRow: View {
    @ObservedObject var model: AppModel
    let change: Change
    @State private var hover = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button { model.open(change) } label: {
                HStack(alignment: .top, spacing: 11) {
                    Circle().fill(change.read ? Color.clear : .blue).frame(width: 6, height: 6).padding(.top, 5).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(change.kind.label, systemImage: change.kind.symbol).font(.caption.weight(.medium)).foregroundStyle(change.kind == .link ? Color.orange : .accentColor)
                            if change.offline { Text("离线").font(.caption2).foregroundStyle(.secondary) }
                            Spacer(minLength: 6)
                            Text(change.timestamp, style: .relative).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(change.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if !change.agents.isEmpty { Text(change.agents.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        if !change.quickSummary.isEmpty { Text(change.quickSummary).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if hover {
                Menu {
                    Button("查看该批次") { model.openBatch(change.batchID, preferred: change.id) }
                    fileActions
                } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("记录选项") }
                .menuStyle(.borderlessButton).fixedSize()
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 12)
        .background(hover ? Color.accentColor.opacity(0.07) : Color.clear)
        .onHover { hover = $0 }
        .contextMenu { Button("查看该批次") { model.openBatch(change.batchID, preferred: change.id) }; fileActions }
    }
    @ViewBuilder private var fileActions: some View {
        Button("在 Finder 中显示") { FileActions.reveal(change.path) }
        Button("打开 SKILL.md") { FileActions.edit(change.path, change.instruction) }.disabled(change.instruction == nil || change.kind == .removed)
        Button("复制路径") { FileActions.copy(change.path) }
        Button("静音此 Skill 1 小时") { model.mute(change.path) }
        Button("永久静音此 Skill") { model.mute(change.path, permanently: true) }
        if let action = ChangeAction.forChange(change) {
            Divider()
            Button(action.title + "…", role: .destructive) { model.requestChangeAction(action) }
                .disabled(model.activityActionBusy || model.stopped)
        }
    }
}

private struct AssetRow: View {
    @ObservedObject var model: AppModel
    let skill: Skill
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 7) {
                PathText(skill.path)
                ForEach(skill.mounts) { mount in
                    Label(mount.label + ": " + mount.path, systemImage: mount.isLink ? "link" : "folder")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Button("在 Finder 中显示") { FileActions.reveal(skill.path) }
                    Button("打开 SKILL.md") { FileActions.edit(skill.path, skill.instruction) }
                    Menu("静音") {
                        Button("1 小时") { model.mute(skill.path) }
                        Button("永久") { model.mute(skill.path, permanently: true) }
                        Button("取消静音") { model.unmute(skill.path) }
                    }.fixedSize()
                }.controlSize(.small)
            }.padding(.top, 8)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(skill.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if skill.modified != .distantPast { Text(skill.modified, style: .relative).font(.caption2).foregroundStyle(.secondary) }
                }
                if !skill.summary.isEmpty { Text(skill.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                HStack(spacing: 5) {
                    ForEach(skill.agents, id: \.self) { label in
                        let color = agentColor(skill.mounts.first { $0.label == label }?.color ?? "blue")
                        Text(label).font(.caption2).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 2).background(color.opacity(0.16), in: Capsule())
                    }
                }
            }
        }
    }
}

func agentColor(_ name: String) -> Color {
    switch name {
    case "mint": .mint; case "orange": .orange; case "purple": .purple; case "pink": .pink
    case "indigo": .indigo; case "teal": .teal; case "yellow": .yellow; case "green": .green; case "gray": .gray
    default: .blue
    }
}

struct PathText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled) }
}