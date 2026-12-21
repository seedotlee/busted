import Foundation

public enum ChangeKind: String, Codable, CaseIterable, Identifiable {
    case added, removed, core, files, mounts, link, moved
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .added: "新增 Skill"
        case .removed: "移除 Skill"
        case .core: "核心指令变更"
        case .files: "附属文件变更"
        case .mounts: "挂载关系变更"
        case .link: "软链异常"
        case .moved: "重命名 / 迁移"
        }
    }
    public var symbol: String {
        switch self {
        case .added: "plus.circle"
        case .removed: "minus.circle"
        case .core: "doc.badge.ellipsis"
        case .files: "doc.on.doc"
        case .mounts: "point.3.connected.trianglepath.dotted"
        case .link: "exclamationmark.triangle"
        case .moved: "arrow.right.circle"
        }
    }
}

public struct FileChange: Codable, Identifiable, Equatable {
    public var id: String { path }
    public let path: String
    public let before: FileState?
    public let after: FileState?
    public var operation: String { before == nil ? "A" : after == nil ? "D" : "M" }
    public var isScript: Bool {
        path.split(separator: "/").dropLast().contains("scripts") || ["sh", "bash", "zsh", "fish", "py", "js", "mjs", "ts", "rb", "pl"].contains((path as NSString).pathExtension.lowercased())
    }
    public var diff: TextDiff? {
        guard before != nil || after != nil,
              before == nil || before?.text != nil,
              after == nil || after?.text != nil else { return nil }
        return .make(old: before?.text, new: after?.text, path: path)
    }
    public var stats: DiffStats? { diff?.stats }
}

public struct Change: Codable, Identifiable, Equatable {
    public let id: UUID
    public let batchID: UUID
    public let timestamp: Date
    public let offline: Bool
    public let kind: ChangeKind
    public let name: String
    public let path: String
    public let formerPath: String?
    public let instruction: String?
    public let mountsBefore: [Mount]
    public let mountsAfter: [Mount]
    public let files: [FileChange]
    public let issue: LinkIssue?
    public var rootIdentity: FileIdentity? = nil
    public var read = false
    public var agents: [String] { Set((mountsBefore + mountsAfter).map(\.label)).sorted() }
    public var scriptChanged: Bool { files.contains { $0.isScript && $0.after != nil } }
    public var isCore: Bool { [.added, .removed, .core, .link].contains(kind) || scriptChanged }
    public var quickSummary: String {
        if let issue {
            let reason = issue.kind == .cycle ? "循环链接" : issue.kind == .inaccessible ? "目标不可读" : "目标不存在"
            return issue.destination.isEmpty ? reason : "\(reason) → \(issue.destination)"
        }
        switch kind {
        case .moved: return "原路径：\(formerPath ?? "—")"
        case .mounts:
            let old = Set(mountsBefore.map(\.id)), new = Set(mountsAfter.map(\.id))
            return "新增 \(new.subtracting(old).count) 个挂载 · 移除 \(old.subtracting(new).count) 个挂载"
        default:
            return ([files.first?.path].compactMap { $0 } + (files.count > 1 ? ["另有 \(files.count - 1) 个文件"] : []) + (scriptChanged ? ["含脚本变更"] : [])).joined(separator: " · ")
        }
    }
}

public enum Reconciler {
    public static func changes(from old: Snapshot, to new: Snapshot, at timestamp: Date = .now,
                               batchID: UUID = UUID(), offline: Bool = false) -> [Change] {
        var output: [Change] = []
        let common = old.sourceIDs.intersection(new.sourceIDs)
        func monitored(_ skill: Skill) -> Bool { skill.mounts.contains { common.contains($0.sourceID) } }
        func emit(_ kind: ChangeKind, before: Skill? = nil, after: Skill? = nil, files: [FileChange] = [], issue: LinkIssue? = nil) {
            guard let path = after?.path ?? before?.path ?? issue?.id else { return }
            output.append(Change(id: UUID(), batchID: batchID, timestamp: timestamp, offline: offline, kind: kind,
                                 name: after?.name ?? before?.name ?? (path as NSString).lastPathComponent,
                                 path: path, formerPath: kind == .moved ? before?.path : nil,
                                 instruction: after?.instruction ?? before?.instruction, mountsBefore: before?.mounts ?? [],
                                 mountsAfter: after?.mounts ?? (issue.map { [$0.mount] } ?? []), files: files, issue: issue,
                                 rootIdentity: after?.identity ?? before?.identity))
        }
        func fileChanges(_ before: Skill?, _ after: Skill?) -> [FileChange] {
            let a = before?.files ?? [:], b = after?.files ?? [:]
            let files = Set(a.keys).union(b.keys).filter { a[$0]?.hash != b[$0]?.hash }
            func rank(_ path: String) -> Int {
                if path == before?.instruction || path == after?.instruction { return 0 }
                return FileChange(path: path, before: a[path], after: b[path]).isScript ? 1 : 2
            }
            return files.sorted { (rank($0), $0) < (rank($1), $1) }.map { FileChange(path: $0, before: a[$0], after: b[$0]) }
        }

        let oldKeys = Set(old.skills.keys), newKeys = Set(new.skills.keys)
        var gone = oldKeys.subtracting(newKeys).compactMap { old.skills[$0] }.filter(monitored)
        var born = newKeys.subtracting(oldKeys).compactMap { new.skills[$0] }.filter(monitored)
        // First seek exact tree matches, then allow a high-similarity move within a parent, with no ambiguous candidates.
        func confidence(_ a: Skill, _ b: Skill) -> Int {
            let overlap = a.files.count { b.files[$0.key]?.hash == $0.value.hash }
            if overlap > 0, overlap == a.files.count, overlap == b.files.count { return 2 }
            let count = max(a.files.count, b.files.count)
            return PathKey.parent(a.path) == PathKey.parent(b.path) && count >= 4 && overlap * 5 >= count * 4 ? 1 : 0
        }
        for tier in [2, 1] {
            var matchedOld = Set<String>(), matchedNew = Set<String>()
            for a in gone.sorted(by: { $0.path < $1.path }) {
                let matches = born.filter { confidence(a, $0) == tier }
                guard matches.count == 1, let b = matches.first,
                      gone.count(where: { confidence($0, b) == tier }) == 1 else { continue }
                matchedOld.insert(a.path); matchedNew.insert(b.path)
                emit(.moved, before: a, after: b, files: fileChanges(a, b))
            }
            gone.removeAll { matchedOld.contains($0.path) }; born.removeAll { matchedNew.contains($0.path) }
        }
        for item in gone.sorted(by: { $0.path < $1.path }) { emit(.removed, before: item, files: fileChanges(item, nil)) }
        for item in born.sorted(by: { $0.path < $1.path }) { emit(.added, after: item, files: fileChanges(nil, item)) }
        for path in oldKeys.intersection(newKeys).sorted() {
            guard let a = old.skills[path], let b = new.skills[path], monitored(a) || monitored(b) else { continue }
            let files = fileChanges(a, b)
            if !files.isEmpty {
                let core = files.contains { $0.path == a.instruction || $0.path == b.instruction }
                emit(core ? .core : .files, before: a, after: b, files: files)
            } else {
                let priorMounts = Set(a.mounts.filter { common.contains($0.sourceID) }.map(\.id))
                let nextMounts = Set(b.mounts.filter { common.contains($0.sourceID) }.map(\.id))
                if priorMounts != nextMounts { emit(.mounts, before: a, after: b) }
            }
        }
        for key in new.issues.keys.sorted() {
            guard let issue = new.issues[key], common.contains(issue.mount.sourceID) else { continue }
            let prior = old.issues[key]
            if prior?.kind != issue.kind || prior?.destination != issue.destination { emit(.link, issue: issue) }
        }
        return output
    }
}
