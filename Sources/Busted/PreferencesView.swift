import BustedCore
import ServiceManagement
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @State private var login = SMAppService.mainApp.status
    @State private var loginError: String?
    @State private var editing: DirectoryDraft?
    @State private var action: DestructiveAction?
    @State private var glob = ""

    var body: some View {
        TabView {
            general.tabItem { Label("通用", systemImage: "gearshape") }
            directories.tabItem { Label("监控目录", systemImage: "folder") }
            notifications.tabItem { Label("通知与过滤", systemImage: "bell.badge") }
            data.tabItem { Label("存储与诊断", systemImage: "externaldrive") }
        }
        .padding(16)
        .onAppear { login = SMAppService.mainApp.status; model.refreshPermission() }
        .sheet(item: $editing) { draft in DirectoryEditor(model: model, draft: draft) }
        .alert(action?.label ?? "确认操作", isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } })) {
            Button("取消", role: .cancel) { action = nil }
            Button(action?.label ?? "确认", role: .destructive) {
                if action == .clear { model.service.clearHistory() }
                else if action == .rebuild { model.service.rebuildBaseline() }
                action = nil
            }
        } message: { Text(action?.message ?? "") }
    }

    private var general: some View {
        Form {
            Section("启动和状态栏") {
                Toggle("登录时启动 Busted", isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: setLogin))
                if login == .requiresApproval {
                    Button("在系统设置中批准登录项") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginError { Text(loginError).foregroundStyle(.orange).font(.caption) }
                Toggle("在菜单栏显示未读数量", isOn: $model.settings.showCount)
            }
            Section("历史保留") {
                Stepper(value: $model.settings.monitoring.retention.events, in: 25...2_000, step: 25) {
                    LabeledContent("最多保留", value: "\(model.settings.monitoring.retention.events) 条")
                }
                Stepper(value: $model.settings.monitoring.retention.days, in: 1...365) {
                    LabeledContent("最多保留", value: "\(model.settings.monitoring.retention.days) 天")
                }
                Text("同时应用两项限制，以先达到的为准。清理历史不会修改受监控文件。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("系统通知") {
                LabeledContent("当前状态", value: model.permission == .authorized ? "已允许" : model.permission == .denied ? "未允许" : "尚未授权")
                Button("打开系统通知设置", action: model.openSystemNotifications)
            }
        }.formStyle(.grouped)
    }

    private var directories: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("忽略 .system 内置目录", isOn: $model.settings.monitoring.rules.ignoreSystem)
                Spacer()
                Button("重新发现", action: model.discover)
                Button("添加目录…") { editing = DirectoryDraft() }
            }
            List {
                ForEach($model.settings.monitoring.sources) { $source in
                    SourceRow(source: $source, status: model.state.statuses[source.id], edit: { editing = DirectoryDraft(source) }, remove: {
                        let id = source.id
                        model.settings.monitoring.sources.removeAll { $0.id == id }
                    })
                }
            }.listStyle(.inset)
            Text("移除目录仅停止监听，不会删除 Skill。未创建的目录可设为创建后监听。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(12)
    }

    private var notifications: some View {
        Form {
            Section("什么时候提醒") {
                Picker("通知级别", selection: $model.settings.monitoring.notifications.level) {
                    ForEach(NotificationLevel.allCases) { Text($0.label).tag($0) }
                }
                Toggle("唤醒或重启后汇总离线变更", isOn: $model.settings.monitoring.notifications.offline)
                Toggle("播放通知提示音", isOn: $model.settings.monitoring.notifications.sound)
                Toggle("暂停时完全停止监听", isOn: $model.settings.pauseStops)
                Text("关闭后，暂停只静音但继续记历史；完全停止期间的变更不会补记。")
                    .font(.caption).foregroundStyle(.secondary)
                Slider(value: $model.settings.monitoring.debounceSeconds, in: 1...10, step: 1) {
                    Text("聚合等待（\(Int(model.settings.monitoring.debounceSeconds)) 秒）")
                }
            }
            Section("已静音的 Skill") {
                let mutes = model.settings.monitoring.notifications.mutedUntil.filter { $0.value > .now }.sorted { $0.key < $1.key }
                if mutes.isEmpty { Text("没有正在静音的 Skill").foregroundStyle(.secondary) }
                ForEach(mutes, id: \.key) { path, until in
                    HStack {
                        VStack(alignment: .leading) {
                            PathText(path)
                            Text(until == .distantFuture ? "永久" : "至 " + until.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("取消静音") { model.unmute(path) }
                    }
                }
            }
            Section("忽略规则") {
                HStack {
                    TextField("例如 references/**/*.log", text: $glob).onSubmit(addGlob)
                    Button("添加", action: addGlob).disabled(glob.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("恢复默认规则") { model.settings.monitoring.rules.globs = IgnoreRules.defaults }
                }
                ForEach(model.settings.monitoring.rules.globs.indices, id: \.self) { index in
                    let pattern = model.settings.monitoring.rules.globs[index]
                    HStack {
                        PathText(pattern)
                        Spacer()
                        Button { model.settings.monitoring.rules.globs.removeAll { $0 == pattern } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("移除此规则").accessibilityLabel("移除 \(pattern)")
                    }
                }
            }
        }.formStyle(.grouped)
    }

    private var data: some View {
        Form {
            Section("本机数据") {
                LabeledContent("SQLite 占用", value: ByteCountFormatter.string(fromByteCount: model.state.storageBytes, countStyle: .file))
                LabeledContent("历史记录", value: "\(model.state.history.count) 条")
                PathText("~/Library/Application Support/Busted/history.sqlite")
                Button("清空历史记录…", role: .destructive) { action = .clear }
                Button("重建扫描基线…") { action = .rebuild }.disabled(model.stopped)
            }
            Section("诊断") {
                LabeledContent("上次对账", value: model.state.lastScan?.formatted() ?? "尚未完成")
                if model.state.diagnostics.isEmpty { Text("未发现扫描问题").foregroundStyle(.secondary) }
                ForEach(Array(model.state.diagnostics.enumerated()), id: \.offset) { _, message in Text(message).foregroundStyle(.orange) }
                Button("导出调试日志…", action: model.exportDiagnostics)
                Text("导出包含目录状态和错误信息，不包含文件快照或 Diff。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private func addGlob() {
        let value = glob.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if !model.settings.monitoring.rules.globs.contains(value) { model.settings.monitoring.rules.globs.append(value) }
        glob = ""
    }
    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch { loginError = "无法更新登录项。请将 Busted 拖入「应用程序」后重试。" }
        login = SMAppService.mainApp.status
    }
}

private enum DestructiveAction {
    case clear, rebuild
    var label: String { self == .clear ? "清空历史记录" : "重建基线" }
    var message: String {
        self == .clear ? "删除保存的事件与 Diff；当前基线及所有 Skill 文件保留。" : "把当前磁盘状态作为下一次对账的起点；不会通知现有差异。已有历史保留。"
    }
}

private struct SourceRow: View {
    @Binding var source: WatchSource
    let status: SourceStatus?
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Toggle("启用 \(source.label)", isOn: $source.enabled).labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                Label(source.label, systemImage: "circle.fill").foregroundStyle(agentColor(source.color)).font(.subheadline.weight(.medium))
                PathText(source.path + (source.isPluginPattern ? "/*/skills" : "")).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if !source.enabled { Text("已关闭").foregroundStyle(.secondary) }
            else if status == .watching { Text("监听中").foregroundStyle(.green) }
            else if status == .inaccessible { Text("无法访问").foregroundStyle(.orange) }
            else if status == .missing {
                VStack(alignment: .trailing) {
                    Text("目录不存在").foregroundStyle(.secondary)
                    Toggle("创建后监听", isOn: $source.waiting).disabled(source.isPluginPattern)
                }
            } else { Text("扫描中").foregroundStyle(.secondary) }
            if !source.preset {
                Menu {
                    Button("编辑目录…", action: edit)
                    Button("移除监控", role: .destructive, action: remove)
                } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("目录操作") }
                .menuStyle(.borderlessButton).fixedSize()
            }
        }.font(.caption).padding(.vertical, 5)
    }
}

private struct DirectoryDraft: Identifiable {
    let id = UUID()
    var existingID: String?
    var path = ""
    var label = ""
    var color = "blue"
    init() {}
    init(_ source: WatchSource) { existingID = source.id; path = source.path; label = source.label; color = source.color }
}

private struct DirectoryEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var draft: DirectoryDraft
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.existingID == nil ? "添加监控目录" : "编辑监控目录").font(.title3.weight(.semibold))
            HStack {
                TextField("目录路径", text: $draft.path).textFieldStyle(.roundedBorder)
                Button("浏览…") { if let selected = model.selectDirectory() { draft.path = selected } }
            }
            TextField("显示别名（可选）", text: $draft.label).textFieldStyle(.roundedBorder)
            Picker("标签颜色", selection: $draft.color) {
                ForEach([("blue", "蓝"), ("mint", "薄荷"), ("orange", "橙"), ("purple", "紫"), ("pink", "粉"), ("green", "绿"), ("gray", "灰")], id: \.0) { key, title in
                    Label(title, systemImage: "circle.fill").foregroundStyle(agentColor(key)).tag(key)
                }
            }
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存目录") {
                    error = model.saveDirectory(path: draft.path, label: draft.label, color: draft.color, id: draft.existingID)
                    if error == nil { dismiss() }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 485)
    }
}