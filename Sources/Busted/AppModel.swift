import AppKit
import BustedCore
import SwiftUI
import UserNotifications

struct AppSettings: Codable {
    var monitoring: MonitoringSettings
    var showCount = false
    var pauseStops = false
    static let key = "busted.settings.v1"

    static func load() -> AppSettings {
        if let data = UserDefaults.standard.data(forKey: key), var saved = try? JSONDecoder().decode(Self.self, from: data) {
            let known = Set(saved.monitoring.sources.map(\.id))
            saved.monitoring.sources += SourceCatalog.presets().filter { !known.contains($0.id) }
            return saved
        }
        return AppSettings(monitoring: MonitoringSettings(sources: SourceCatalog.presets()))
    }
}

enum ActivityCommand {
    case clearHistory
    case files(ChangeAction, ChangeActionPreview)

    var title: String {
        switch self {
        case .clearHistory: "清空历史记录"
        case .files(let action, _): action.title
        }
    }

    var progress: String {
        switch self {
        case .clearHistory: "正在清空历史…"
        case .files(.remove, _): "正在移除…"
        case .files(.restore, _): "正在还原…"
        }
    }

    var success: String {
        switch self {
        case .clearHistory: "历史记录已清空。"
        case .files(.remove, _): "Skill 已移到废纸篓。"
        case .files(.restore, _): "已还原本次变更。"
        }
    }
}

enum ActivityOperation {
    case checking(UUID)
    case confirm(ActivityCommand)
    case running(ActivityCommand)
    case feedback(String, isError: Bool)
}

@MainActor
final class AppModel: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            if !isSmoke, let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: AppSettings.key) }
            if oldValue.monitoring != settings.monitoring { service.update(settings: settings.monitoring) }
            onVisualChange?()
        }
    }
    @Published private(set) var state = MonitorUpdate()
    @Published var permission = UNAuthorizationStatus.notDetermined { didSet { onVisualChange?() } }
    @Published var noticeError: String?
    @Published private(set) var activityOperation: ActivityOperation?
    var activityActionBusy: Bool {
        switch activityOperation {
        case .checking, .confirm, .running: true
        default: false
        }
    }
    let isSmoke: Bool
    var service: MonitorService!
    var onVisualChange: (() -> Void)?
    var onUpdate: ((MonitorUpdate) -> Void)?
    var onDetail: (([Change], UUID?) -> Void)?
    var onPreferences: (() -> Void)?
    private var notifications: NotificationService?
    private var pendingNotification: (NotificationService.Action, UUID, UUID?)?

    init(fixture: URL? = nil) {
        isSmoke = fixture != nil
        if let fixture {
            var monitoring = MonitoringSettings(sources: [WatchSource(path: fixture.appendingPathComponent("skills").path, label: "Smoke")])
            monitoring.debounceSeconds = 1
            settings = AppSettings(monitoring: monitoring)
        } else { settings = AppSettings.load() }
        let storage = fixture ?? URL.applicationSupportDirectory.appendingPathComponent("Busted", isDirectory: true)
        let executor = fixture.map { directory in
            ChangeActionExecutor { url in
                let bin = directory.appendingPathComponent("fixture-trash")
                try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(UUID().uuidString))
            }
        } ?? ChangeActionExecutor()
        service = MonitorService(settings: settings.monitoring, database: storage.appendingPathComponent("history.sqlite"), changeExecutor: executor) { [weak self] update in
            // MonitorService always delivers to the main queue for the app.
            MainActor.assumeIsolated { self?.receive(update) }
        }
        if !isSmoke {
            let center = NotificationService()
            center.onResponse = { [weak self] in self?.notificationAction($0, batch: $1, primary: $2) }
            center.onPermission = { [weak self] in self?.permission = $0 }
            center.onError = { [weak self] in self?.noticeError = $0 }
            notifications = center
        }
    }

    func start() { notifications?.start(); service.request(reason: .initial) }
    func refreshPermission() { notifications?.refresh() }
    var unread: Int { state.history.count { !$0.read } }
    var paused: Bool { settings.monitoring.pause?.active(at: .now) ?? false }
    var stopped: Bool { paused && settings.monitoring.pause?.stopMonitoring == true }
    var alert: Bool { !state.snapshot.issues.isEmpty || permission == .denied || !state.diagnostics.isEmpty }
    var activeSources: Int { state.statuses.values.count { $0 == .watching } }
    var sources: [String] { Set(settings.monitoring.sources.map(\.label) + state.history.flatMap(\.agents)).sorted() }
    var statusLabel: String { stopped ? "已暂停" : paused ? "已静音" : state.lastScan == nil ? "准备中" : "监听中" }

    func pause(minutes: Double? = nil, tomorrow: Bool = false) {
        let until: Date?
        if tomorrow {
            let calendar = Calendar.current
            let next = calendar.date(byAdding: .day, value: 1, to: .now) ?? .now
            until = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: next)
        } else { until = minutes.map { Date().addingTimeInterval($0 * 60) } }
        settings.monitoring.pause = PauseState(until: until, stopMonitoring: settings.pauseStops)
    }
    func resume() { settings.monitoring.pause = nil }
    func mute(_ path: String, permanently: Bool = false) {
        settings.monitoring.notifications.mutedUntil[path] = permanently ? .distantFuture : .now.addingTimeInterval(3600)
    }
    func unmute(_ path: String) { settings.monitoring.notifications.mutedUntil.removeValue(forKey: path) }
    func readAll() { markRead(state.history) }
    func rescan() { service.request(reason: .manual) }
    func discover() {
        let known = Set(settings.monitoring.sources.map(\.id))
        settings.monitoring.sources += SourceCatalog.presets().filter { !known.contains($0.id) }
        rescan()
    }
    func open(_ change: Change) { present([change], preferred: change.id) }

    func requestChangeAction(_ action: ChangeAction) {
        guard !activityActionBusy, !stopped else { return }
        let request = UUID()
        activityOperation = .checking(request)
        service.previewAction(action) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, case .checking(request) = self.activityOperation else { return }
                switch result {
                case .success(let preview): self.activityOperation = .confirm(.files(action, preview))
                case .failure(let error): self.activityOperation = .feedback(error.localizedDescription, isError: true)
                }
            }
        }
    }

    func requestClearActivity() {
        guard !activityActionBusy, !state.history.isEmpty else { return }
        activityOperation = .confirm(.clearHistory)
    }

    func cancelActivityOperation() {
        if case .running = activityOperation { return }
        activityOperation = nil
    }

    func confirmActivityOperation() {
        guard case .confirm(let command) = activityOperation else { return }
        activityOperation = .running(command)
        let complete: (Result<Void, Error>) -> Void = { [weak self] result in
            MainActor.assumeIsolated {
                switch result {
                case .success: self?.activityOperation = .feedback(command.success, isError: false)
                case .failure(let error): self?.activityOperation = .feedback(error.localizedDescription, isError: true)
                }
            }
        }
        switch command {
        case .clearHistory: service.clearHistory(completion: complete)
        case .files(let action, let preview): service.performAction(action, preview: preview, completion: complete)
        }
    }
    func openBatch(_ id: UUID, preferred: UUID? = nil) { present(state.history.filter { $0.batchID == id }, preferred: preferred) }
    func openSystemNotifications() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
    }
    func selectDirectory() -> String? {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.showsHiddenFiles = true; panel.prompt = "选择目录"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
    func saveDirectory(path raw: String, label: String, color: String, id: String?) -> String? {
        let path = PathKey.normalize(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard path.hasPrefix("/"), path != "/" else { return "请输入绝对路径，或使用 ~ 开头的路径。" }
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard normalized != "/" else { return "请选择具体的 Skill 目录。" }
        guard !settings.monitoring.sources.contains(where: { $0.id != id && $0.path == normalized }) else { return "这个目录已在列表中。" }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir) && !isDir.boolValue { return "该路径指向文件，不是目录。" }
        let title = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.isEmpty ? (normalized as NSString).lastPathComponent : title
        if let id, let index = settings.monitoring.sources.firstIndex(where: { $0.id == id }) {
            let old = settings.monitoring.sources[index]
            let identity = old.path == normalized ? old.id : UUID().uuidString
            settings.monitoring.sources[index] = WatchSource(id: identity, path: normalized, label: name, color: color, enabled: old.enabled)
        } else {
            settings.monitoring.sources.append(WatchSource(id: UUID().uuidString, path: normalized, label: name, color: color))
        }
        return nil
    }
    func exportDiagnostics() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Busted-diagnostics.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let heading = ["Busted \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")",
                       ProcessInfo.processInfo.operatingSystemVersionString,
                       "Sources: \(activeSources); Skills: \(state.snapshot.skills.count); Links: \(state.snapshot.issues.count)",
                       "Database bytes: \(state.storageBytes)", "Last scan: \(state.lastScan?.ISO8601Format() ?? "—")"]
        let statuses = settings.monitoring.sources.map { "\($0.label): \(state.statuses[$0.id]?.rawValue ?? "pending")" }
        do { try (heading + statuses + state.diagnostics).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) }
        catch { noticeError = error.localizedDescription }
    }

    private func receive(_ update: MonitorUpdate) {
        state = update
        if let completedPause = update.completedPause, settings.monitoring.pause == completedPause {
            settings.monitoring.pause = nil
        }
        onVisualChange?()
        if let summary = update.notification { notifications?.post(summary) }
        if let (action, batch, primary) = pendingNotification, update.lastScan != nil {
            pendingNotification = nil; notificationAction(action, batch: batch, primary: primary)
        }
        onUpdate?(update)
    }
    private func notificationAction(_ action: NotificationService.Action, batch: UUID, primary: UUID?) {
        guard let change = state.history.first(where: { $0.id == primary }) ?? state.history.first(where: { $0.batchID == batch }) else {
            if state.lastScan == nil { pendingNotification = (action, batch, primary) }
            else if action == .view { onDetail?([], nil) }
            return
        }
        switch action {
        case .view: openBatch(batch, preferred: primary)
        case .finder: FileActions.reveal(change.path); markRead([change])
        case .mute: mute(change.path); markRead([change])
        }
    }
    private func present(_ rows: [Change], preferred: UUID?) { markRead(rows); onDetail?(rows, preferred) }
    private func markRead(_ rows: [Change]) { service.markRead(ids: Set(rows.filter { !$0.read }.map(\.id))) }
}

@MainActor
struct FileActions {
    static func reveal(_ path: String) {
        let fm = FileManager.default
        let original = URL(fileURLWithPath: path)
        if fm.fileExists(atPath: path) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil {
            NSWorkspace.shared.activateFileViewerSelecting([original]); return
        }
        var parent = original.deletingLastPathComponent()
        while !fm.fileExists(atPath: parent.path), parent.path != "/" { parent.deleteLastPathComponent() }
        NSWorkspace.shared.open(parent)
    }
    static func edit(_ root: String, _ instruction: String?) {
        guard let instruction else { return }
        let url = URL(fileURLWithPath: root).appendingPathComponent(instruction)
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.open(url) }
    }
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
}
