import Foundation

public struct MonitorUpdate {
    public var snapshot = Snapshot()
    public var history: [Change] = []
    public var statuses: [String: SourceStatus] = [:]
    public var diagnostics: [String] = []
    public var lastScan: Date?
    public var notification: NotificationSummary?
    public var completedPause: PauseState?
    public var storageBytes: Int64 = 0
    public init() {}
}

public final class MonitorService {
    public enum Reason { case initial, wake, filesystem, manual, configuration, resume }
    private let queue = DispatchQueue(label: "busted.monitor", qos: .utility)
    private let delivery: DispatchQueue
    private let onUpdate: (MonitorUpdate) -> Void
    private let database: URL
    private let changeExecutor: ChangeActionExecutor
    private lazy var watcher = FSEventMonitor(queue: queue)
    private var store: Store?
    private var state = MonitorUpdate()
    private var baseline: Snapshot?
    private var settings: MonitoringSettings
    private var lastRules: IgnoreRules?
    private var interests = Set<String>()
    private var pendingPaths = Set<String>()
    private var needsFull = false
    private var needsReset = false
    private var needsOffline = false
    private var needsBaseline = false
    private var firstSignal: Date?
    private var pendingTask: DispatchWorkItem?
    private var retryTask: DispatchWorkItem?
    private var retryDelay: Double = 1
    private var resumeTask: DispatchWorkItem?
    private var sleeping = false
    private var closed = false

    public init(settings: MonitoringSettings, database: URL, delivery: DispatchQueue = .main,
                changeExecutor: ChangeActionExecutor = .init(), onUpdate: @escaping (MonitorUpdate) -> Void) {
        self.settings = settings; self.database = database; self.delivery = delivery; self.onUpdate = onUpdate
        self.changeExecutor = changeExecutor
    }

    public func request(reason: Reason) { queue.async { [weak self] in self?.handle(reason) } }

    public func willSleep() {
        queue.async { [weak self] in
            guard let self, !closed else { return }
            sleeping = true; pendingTask?.cancel(); retryTask?.cancel(); retryTask = nil; firstSignal = nil
        }
    }

    public func update(settings next: MonitoringSettings) {
        queue.async { [weak self] in
            guard let self, !closed else { return }
            let old = settings
            settings = next
            armPauseTimer()
            if next.pause?.stopMonitoring == true && next.pause?.active(at: .now) == true {
                needsBaseline = true
                suspendWatch(); publish(); return
            }
            if old.pause?.stopMonitoring == true && old.pause != next.pause { needsBaseline = true }
            if old.sources != next.sources || old.rules != next.rules || old.retention != next.retention || needsBaseline {
                if !sleeping { handle(.configuration) }
            }
        }
    }

    public func previewAction(_ action: ChangeAction, completion: @escaping (Result<ChangeActionPreview, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result {
                try self.checkActionAvailable(action)
                return try self.changeExecutor.preview(action, sources: self.settings.sources, known: self.state.snapshot)
            }
            delivery.async { completion(result) }
        }
    }

    public func performAction(_ action: ChangeAction, preview: ChangeActionPreview, completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            do { try checkActionAvailable(action) } catch {
                delivery.async { completion(.failure(error)) }
                return
            }
            let result = Result {
                try self.changeExecutor.perform(action, sources: self.settings.sources, known: self.state.snapshot, preview: preview)
            }
            // Reconcile even on error: a filesystem failure may have left a partial change.
            pendingPaths.insert(action.change.path)
            let scanError = performScan()
            let outcome = result.flatMap { _ -> Result<Void, Error> in
                if let scanError {
                    return .failure(ChangeActionError("文件操作已完成，但动态未能更新：\(scanError.localizedDescription)"))
                }
                let skill = self.state.snapshot.skills[action.change.path]
                let verified: Bool
                switch action {
                case .remove: verified = skill == nil
                case .restore:
                    verified = skill.map { skill in
                        action.change.files.allSatisfy { skill.files[$0.path]?.hash == $0.before?.hash }
                    } ?? false
                }
                guard verified else {
                    return .failure(ChangeActionError("文件操作已完成，但未能在动态中核对结果。请查看扫描诊断或重新扫描。"))
                }
                return .success(())
            }
            delivery.async { completion(outcome) }
        }
    }

    private func checkActionAvailable(_ action: ChangeAction) throws {
        guard !closed, !sleeping, settings.pause?.stopMonitoring != true || settings.pause?.active(at: .now) == false else {
            throw ChangeActionError("请先恢复监听，再操作 Skill 文件。")
        }
        guard state.history.contains(where: { $0.id == action.change.id }) else {
            throw ChangeActionError("这条记录已不在历史中。")
        }
    }

    public func markRead(ids: Set<UUID>) {
        queue.async { [weak self] in
            guard let self, !closed else { return }
            do {
                try getStore().markRead(ids: ids)
                for index in state.history.indices where ids.contains(state.history[index].id) { state.history[index].read = true }
                publish()
            } catch { fail(error) }
        }
    }

    public func clearHistory(completion: ((Result<Void, Error>) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self, !closed else { return }
            let result = Result { try self.getStore().clearHistory() }
            switch result {
            case .success: state.history = []; publish()
            case .failure(let error): fail(error)
            }
            if let completion { delivery.async { completion(result) } }
        }
    }

    public func rebuildBaseline() {
        queue.async { [weak self] in
            guard let self, !closed else { return }
            needsBaseline = true; handle(.manual)
        }
    }

    public func close() {
        queue.sync {
            closed = true; pendingTask?.cancel(); retryTask?.cancel(); resumeTask?.cancel()
            watcher.stop(); store = nil
        }
    }

    private func getStore() throws -> Store {
        if let store { return store }
        let opened = try Store(url: database)
        store = opened
        return opened
    }

    private func handle(_ reason: Reason) {
        guard !closed else { return }
        if reason == .wake { sleeping = false }
        if reason == .initial || reason == .wake {
            needsOffline = true
            if settings.pause?.stopMonitoring == true { needsBaseline = true }
            armPauseTimer()
        }
        if sleeping { return }
        if settings.pause?.stopMonitoring == true && settings.pause?.active(at: .now) == true {
            needsBaseline = true
            suspendWatch()
            do {
                if baseline == nil { baseline = try getStore().loadSnapshot(); state.history = try getStore().history() }
                state.snapshot = baseline ?? Snapshot(); publish()
            } catch { fail(error) }
            return
        }
        if reason == .wake {
            needsFull = true; needsReset = true
            armScan()
        } else {
            if reason != .filesystem { needsFull = true }
            performScan()
        }
    }

    private func suspendWatch() {
        pendingTask?.cancel(); retryTask?.cancel(); retryTask = nil
        firstSignal = nil; pendingPaths.removeAll()
        watcher.stop(); interests.removeAll()
    }

    private func receive(_ signal: FileSignal) {
        guard !closed, !sleeping else { return }
        let relevant = signal.paths.filter { event in
            interests.contains { PathKey.overlaps($0, event) }
        }
        guard signal.requiresFullScan || !relevant.isEmpty else { return }
        pendingPaths.formUnion(relevant)
        needsFull = needsFull || signal.requiresFullScan
        needsReset = needsReset || signal.rootChanged
        armScan()
    }

    private func armScan() {
        let now = Date()
        if firstSignal == nil { firstSignal = now }
        let deadline = Debounce.deadline(first: firstSignal ?? now, last: now, seconds: settings.debounceSeconds)
        pendingTask?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.handle(.filesystem) }
        pendingTask = task
        queue.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSince(now)), execute: task)
    }

    private func armPauseTimer() {
        resumeTask?.cancel()
        guard let pause = settings.pause, let until = pause.until else { return }
        let delay = until.timeIntervalSinceNow
        guard delay > 0 else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if pause.stopMonitoring { handle(.resume) } else { publish() }
        }
        resumeTask = task
        queue.asyncAfter(deadline: .now() + delay, execute: task)
    }

    @discardableResult
    private func performScan() -> Error? {
        pendingTask?.cancel(); retryTask?.cancel(); retryTask = nil; firstSignal = nil
        let dirty: Set<String>? = needsFull || pendingPaths.isEmpty ? nil : pendingPaths
        let reset = needsReset
        pendingPaths.removeAll(); needsFull = false; needsReset = false
        do {
            let store = try getStore()
            if baseline == nil { baseline = try store.loadSnapshot(); state.history = try store.history() }
            let old = baseline ?? Snapshot()
            let scanner = Scanner()
            var scanned = scanner.scan(sources: settings.sources, rules: settings.rules, previous: old, dirtyPaths: dirty)
            let previousRoots = watcher.roots
            var watching = install(scanned, force: reset)
            if watching && (reset || watcher.roots != previousRoots) {
                // Only catch up for a real stream replacement, not a redundant child path.
                scanned = scanner.scan(sources: settings.sources, rules: settings.rules, previous: scanned.snapshot)
                watching = install(scanned, force: false)
            }
            let now = Date()
            let comparison = lastRules.map { oldRules in
                settings.rules == oldRules ? old : projected(old, onto: scanned.snapshot, oldRules: oldRules)
            } ?? old
            let events = baseline == nil || needsBaseline ? [] : Reconciler.changes(from: comparison, to: scanned.snapshot, at: now, offline: needsOffline)
            if baseline != scanned.snapshot || !events.isEmpty || state.lastScan == nil || lastRules != settings.rules || dirty == nil {
                try store.commit(snapshot: scanned.snapshot, changes: events, retention: settings.retention, now: now)
                baseline = scanned.snapshot
                state.history = try store.history()
            }
            lastRules = settings.rules
            state.snapshot = scanned.snapshot; state.statuses = scanned.sourceStatuses; state.lastScan = now
            state.diagnostics = Array(scanned.diagnostics.prefix(100))
            if !watching { state.diagnostics.append("文件监听无法启动。可以在菜单中手动重新扫描。") }
            let isPaused = settings.pause?.active(at: now) ?? false
            if let pause = settings.pause, !isPaused {
                settings.pause = nil
                state.completedPause = pause
            }
            let retained = Set(state.history.map(\.id))
            state.notification = isPaused ? nil : BatchPolicy.notification(for: events.filter { retained.contains($0.id) }, preferences: settings.notifications, at: now)
            needsBaseline = false; needsOffline = false; retryDelay = 1
            publish()
            return nil
        } catch {
            // The consumed dirty set was not durably reconciled. A full retry
            // also reloads history if the commit succeeded but reading it failed.
            needsFull = true
            needsReset = reset
            let task = DispatchWorkItem { [weak self] in self?.handle(.filesystem) }
            retryTask = task
            queue.asyncAfter(deadline: .now() + retryDelay, execute: task)
            retryDelay = min(30, retryDelay * 2)
            fail(error)
            return error
        }
    }

    private func install(_ scanned: ScanResult, force: Bool) -> Bool {
        interests = scanned.interests
        return watcher.replace(paths: scanned.watchPaths, force: force) { [weak self] signal in self?.receive(signal) }
    }

    private func projected(_ old: Snapshot, onto next: Snapshot, oldRules: IgnoreRules) -> Snapshot {
        var comparison = old
        func ignores(_ rules: IgnoreRules, _ path: String, directory: Bool) -> Bool {
            let parts = path.split(separator: "/")
            return parts.indices.contains { index in
                rules.ignores(parts[...index].joined(separator: "/"), directory: directory || index < parts.count - 1)
            }
        }
        for (path, var prior) in old.skills {
            if !prior.mounts.isEmpty && prior.mounts.allSatisfy({ settings.rules.ignores(($0.path as NSString).lastPathComponent, directory: true) }) {
                comparison.skills.removeValue(forKey: path); continue
            }
            for key in prior.files.keys where key != prior.instruction && ignores(settings.rules, key, directory: false) {
                prior.files.removeValue(forKey: key)
            }
            if let current = next.skills[path] {
                for (key, value) in current.files where prior.files[key] == nil && ignores(oldRules, key, directory: false) { prior.files[key] = value }
                prior.mounts.removeAll { settings.rules.ignores(($0.path as NSString).lastPathComponent, directory: true) }
                for mount in current.mounts where !prior.mounts.contains(mount) && oldRules.ignores((mount.path as NSString).lastPathComponent, directory: true) { prior.mounts.append(mount) }
            }
            comparison.skills[path] = prior
        }
        for (path, current) in next.skills where comparison.skills[path] == nil && !current.mounts.isEmpty {
            if current.mounts.allSatisfy({ oldRules.ignores(($0.path as NSString).lastPathComponent, directory: true) }) { comparison.skills[path] = current }
        }
        for (path, issue) in next.issues where oldRules.ignores((path as NSString).lastPathComponent, directory: true) { comparison.issues[path] = issue }
        return comparison
    }

    private func fail(_ error: Error) {
        state.diagnostics = ["本地对账失败：\(error.localizedDescription)"]
        publish()
    }

    private func publish() {
        state.storageBytes = (try? database.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let update = state, callback = onUpdate
        state.notification = nil
        state.completedPause = nil
        delivery.async { callback(update) }
    }
}
