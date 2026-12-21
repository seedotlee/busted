import Foundation

public enum NotificationLevel: String, Codable, CaseIterable, Identifiable {
    case all, core, quiet
    public var id: String { rawValue }
    public var label: String { switch self { case .all: "全部变更"; case .core: "仅核心变更"; case .quiet: "仅静默记录" } }
}

public struct NotificationPreferences: Codable, Equatable {
    public var level = NotificationLevel.all
    public var offline = true
    public var sound = true
    public var mutedUntil: [String: Date] = [:]
    public init() {}
}

public struct NotificationSummary {
    public let batchID: UUID
    public let primaryID: UUID
    public let count: Int
    public let offline: Bool
    public let single: Bool
    public let title: String
    public let subtitle: String
    public let body: String
    public let sound: Bool
}

public enum BatchPolicy {
    public static func notification(for events: [Change], preferences: NotificationPreferences, at date: Date) -> NotificationSummary? {
        guard preferences.level != .quiet,
              let first = events.first,
              !first.offline || preferences.offline else { return nil }
        let eligible = events.filter { event in
            guard event.batchID == first.batchID, preferences.level != .core || event.isCore else { return false }
            return [event.path, event.formerPath].compactMap { $0 }.allSatisfy { (preferences.mutedUntil[$0] ?? .distantPast) <= date }
        }
        guard let primary = eligible.first else { return nil }
        let agents = Set(eligible.flatMap(\.agents)).sorted()
        let single = eligible.count == 1 && events.count == 1 && !first.offline
        let names = Array(Set(eligible.map(\.name)).sorted().prefix(4)).joined(separator: "、")
        let unusual = Set(eligible.filter { [.added, .removed, .core, .files, .moved].contains($0.kind) }.map(\.path)).count >= 5
        let counts = ChangeKind.allCases.compactMap { kind -> String? in
            let count = eligible.count { $0.kind == kind }
            return count == 0 ? nil : "\(kind.label) \(count)"
        }.joined(separator: " · ")
        let title = first.offline ? "离线变更 · \(eligible.count) 条" : single ? "\(primary.kind.label)：\(primary.name)" : "\(unusual ? "批量变更" : "Skill 变更") · \(eligible.count) 条"
        let body: String
        if single, let file = primary.files.first, let stats = file.stats {
            body = "\(file.path) (+\(stats.added) / −\(stats.removed))" + (primary.files.count > 1 ? " · 另有 \(primary.files.count - 1) 个文件" : "") + (primary.scriptChanged ? " · 含脚本变更" : "")
        } else { body = single ? primary.quickSummary : "\(counts)\n\(names)" }
        return NotificationSummary(batchID: primary.batchID, primaryID: primary.id, count: eligible.count, offline: first.offline,
                                   single: single, title: title, subtitle: agents.isEmpty ? "" : "影响：" + agents.joined(separator: " · "),
                                   body: body, sound: preferences.sound)
    }
}

public enum Debounce {
    public static func deadline(first: Date, last: Date, seconds: Double) -> Date {
        min(first.addingTimeInterval(10), last.addingTimeInterval(min(10, max(1, seconds))))
    }
}

public struct PauseState: Codable, Equatable {
    public let until: Date?
    public let stopMonitoring: Bool
    public init(until: Date?, stopMonitoring: Bool) { self.until = until; self.stopMonitoring = stopMonitoring }
    public func active(at date: Date) -> Bool { until.map { date < $0 } ?? true }
}

public struct MonitoringSettings: Codable, Equatable {
    public var sources: [WatchSource]
    public var rules = IgnoreRules()
    public var notifications = NotificationPreferences()
    public var retention = Retention()
    public var debounceSeconds: Double = 2
    public var pause: PauseState?
    public init(sources: [WatchSource]) { self.sources = sources }
}
