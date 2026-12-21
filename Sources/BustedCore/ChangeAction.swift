import CryptoKit
import Darwin
import Foundation

public enum ChangeAction {
    case remove(Change)
    case restore(Change)

    public static func forChange(_ change: Change) -> Self? {
        switch change.kind {
        case .added: return .remove(change)
        case .core, .files: return .restore(change)
        default: return nil
        }
    }
    public var change: Change { switch self { case .remove(let item), .restore(let item): item } }
    public var title: String { switch self { case .remove: "移除 Skill"; case .restore: "还原本次变更" } }
}

public struct ChangeActionPreview {
    public let path: String
    public let files: [String]
    fileprivate let changeID: UUID
    fileprivate let root: FileIdentity
    fileprivate let parents: [String: FileIdentity]
}

struct ChangeActionError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

public struct ChangeActionExecutor {
    private let trash: (URL) throws -> Void
    public init() { self.init { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) } }
    public init(trash: @escaping (URL) throws -> Void) { self.trash = trash }

    public func preview(_ action: ChangeAction, sources: [WatchSource], known: Snapshot = .init()) throws -> ChangeActionPreview {
        try validated(action, sources: sources, known: known) { root, patches in
            try makePreview(action, root: root, patches: patches)
        }
    }

    public func perform(_ action: ChangeAction, sources: [WatchSource], known: Snapshot = .init(), preview: ChangeActionPreview? = nil) throws {
        try validated(action, sources: sources, known: known) { root, patches in
            if let preview {
                let live = try makePreview(action, root: root, patches: patches)
                guard live.changeID == preview.changeID, live.root == preview.root, live.parents == preview.parents else {
                    throw conflict(action.change.path)
                }
            }
            switch action {
            case .remove:
                // Trash takes a URL rather than a directory descriptor. Check the name still refers to the inspected inode.
                try withDirectory(action.change.path) { live in
                    guard try identity(root) == identity(live) else { throw conflict(action.change.path) }
                }
                try trash(URL(fileURLWithPath: action.change.path, isDirectory: true))
            case .restore:
                var applied: [Applied] = []
                defer { for step in applied { close(step.parent) } }
                do {
                    for patch in patches {
                        try withDirectory(action.change.path) { live in
                            guard try identity(root) == identity(live) else { throw conflict(action.change.path) }
                        }
                        let step = try apply(patch, in: root)
                        applied.append(step)
                        try checkLocation(step, rootPath: action.change.path)
                    }
                } catch {
                    var failures: [String] = []
                    for step in applied.reversed() {
                        do { try revert(step) }
                        catch { failures.append("\(step.patch.path)：\(error.localizedDescription)") }
                    }
                    if !failures.isEmpty {
                        throw ChangeActionError("还原未完成，部分文件可能已变动：\(failures.joined(separator: "、"))。\n\(error.localizedDescription)")
                    }
                    throw error
                }
                let leftover = applied.compactMap { step -> String? in
                    guard let backup = step.backup else { return nil }
                    let candidate = PathKey.child(PathKey.parent(PathKey.child(action.change.path, step.patch.path)), backup)
                    do {
                        try checkLocation(step, rootPath: action.change.path)
                        // The original inode may still be held open by an editor. Never unlink it permanently.
                        try trash(URL(fileURLWithPath: candidate))
                        return nil
                    } catch { return (try? actualPath(step.parent, name: backup)) ?? candidate }
                }
                if !leftover.isEmpty {
                    throw ChangeActionError("文件已还原，但无法清理临时副本：\(leftover.joined(separator: "、"))。")
                }
            }
        }
    }

    private func validated<T>(_ action: ChangeAction, sources: [WatchSource], known: Snapshot,
                              _ body: (Int32, [Patch]) throws -> T) throws -> T {
        let change = action.change
        guard ChangeAction.forChange(change)?.title == action.title, !change.files.isEmpty else {
            throw ChangeActionError("这条记录不支持此操作。")
        }
        let scanned = Scanner().scan(sources: sources, previous: known, dirtyPaths: [])
        guard let item = scanned.snapshot.skills[change.path], !item.mounts.isEmpty else {
            throw ChangeActionError("当前监控目录中找不到这个 Skill。")
        }
        if let expected = change.rootIdentity, FileIdentity.directory(at: change.path) != expected { throw conflict(change.path) }
        switch action {
        case .remove:
            let allSources = sources.map { source in var source = source; source.enabled = true; return source }
            var broadRules = IgnoreRules(); broadRules.ignoreSystem = false; broadRules.globs = []
            let topology = Scanner().scan(sources: allSources, rules: broadRules, previous: scanned.snapshot, dirtyPaths: [])
            let containsSource = sources.contains { source in
                let path = PathKey.normalize(source.path)
                if PathKey.contains(change.path, path) { return true }
                if case .found(let resolved) = FileLookup.resolve(path) { return PathKey.contains(change.path, resolved) }
                return false
            }
            let containsOtherSkill = topology.snapshot.skills.keys.contains { $0 != change.path && PathKey.contains(change.path, $0) }
            guard !containsSource, !containsOtherSkill else {
                throw ChangeActionError("这个目录包含其他受监控的 Skill 或监控源，不会被移除。")
            }
            guard change.mountsAfter.count == 1, change.mountsAfter.first?.isLink == false,
                  let mounts = topology.snapshot.skills[change.path]?.mounts, mounts.count == 1, mounts.first?.isLink == false,
                  !topology.sourceStatuses.values.contains(.inaccessible),
                  let mount = mounts.first, case .found(let canonical) = FileLookup.resolve(mount.path), canonical == change.path else {
                throw ChangeActionError("无法确认这是独立挂载的 Skill。共享或软链 Skill 不会被移除。")
            }
            let expected = try change.files.reduce(into: [String: FileState]()) { result, entry in
                guard entry.before == nil, let after = entry.after, result.updateValue(after, forKey: entry.path) == nil else {
                    throw ChangeActionError("新增记录的文件快照不完整。")
                }
            }
            let dirs = Set(expected.keys.flatMap { path -> [String] in
                let parts = path.split(separator: "/")
                return parts.indices.dropFirst().map { parts.prefix($0).joined(separator: "/") }
            })
            return try withDirectory(change.path) { root in
                if let expected = change.rootIdentity, try identity(root) != expected { throw conflict(change.path) }
                var found = Set<String>()
                try checkTree(root, prefix: "", expected: expected, directories: dirs, found: &found)
                guard found == Set(expected.keys) else { throw conflict(change.path) }
                return try body(root, [])
            }
        case .restore:
            return try withDirectory(change.path) { root in
                if let expected = change.rootIdentity, try identity(root) != expected { throw conflict(change.path) }
                var seen = Set<String>()
                let patches = try change.files.map { entry -> Patch in
                    guard seen.insert(entry.path).inserted else { throw conflict(entry.path) }
                    _ = try text(from: entry.after, path: entry.path)
                    let oldBytes = try text(from: entry.before, path: entry.path)
                    let (parentID, currentMode) = try withParent(root, of: entry.path) { parent, name in
                        try (identity(parent), checkFile(parent, name, expected: entry.after, path: entry.path))
                    }
                    guard oldBytes == nil || currentMode != nil || entry.before?.permissions != nil else {
                        throw ChangeActionError("缺少 \(entry.path) 的原权限快照，无法安全重建。")
                    }
                    return Patch(path: entry.path, parentID: parentID, rootID: try identity(root), current: entry.after,
                                 replacement: entry.before, oldBytes: oldBytes, mode: entry.before?.permissions ?? currentMode ?? 0o600)
                }
                return try body(root, patches)
            }
        }
    }

    private func makePreview(_ action: ChangeAction, root: Int32, patches: [Patch]) throws -> ChangeActionPreview {
        ChangeActionPreview(path: action.change.path, files: action.change.files.map(\.path), changeID: action.change.id,
                            root: try identity(root), parents: Dictionary(uniqueKeysWithValues: patches.map { ($0.path, $0.parentID) }))
    }

    private struct Patch {
        let path: String
        let parentID: FileIdentity
        let rootID: FileIdentity
        let current: FileState?
        let replacement: FileState?
        let oldBytes: Data?
        let mode: UInt16
    }
    private struct Applied {
        let patch: Patch
        let parent: Int32
        let name: String
        let backup: String?
    }

    private func apply(_ patch: Patch, in root: Int32) throws -> Applied {
        try withParent(root, of: patch.path) { parent, name in
            guard try identity(parent) == patch.parentID else { throw conflict(patch.path) }
            let owned = fcntl(parent, F_DUPFD_CLOEXEC, 0)
            guard owned >= 0 else { throw io(patch.path) }
            do {
                _ = try checkFile(parent, name, expected: patch.current, path: patch.path)
                let backup: String?
                if let data = patch.oldBytes {
                    backup = try place(data, patch: patch, parent: parent, name: name)
                } else {
                    let temp = temporaryName()
                    try rename(parent, from: name, to: temp, flags: RENAME_EXCL, path: patch.path)
                    do { _ = try checkFile(parent, temp, expected: patch.current, path: patch.path) }
                    catch {
                        guard renameatx_np(parent, temp, parent, name, UInt32(RENAME_EXCL)) == 0 else {
                            throw ChangeActionError("文件位置已变动。原文件保留于 \(temp)，请检查 \(patch.path)。")
                        }
                        throw error
                    }
                    backup = temp
                }
                return Applied(patch: patch, parent: owned, name: name, backup: backup)
            } catch { close(owned); throw error }
        }
    }

    private func checkLocation(_ step: Applied, rootPath: String) throws {
        try withDirectory(rootPath) { live in
            guard try identity(live) == step.patch.rootID else { throw conflict(step.patch.path) }
            try withParent(live, of: step.patch.path) { parent, _ in
                guard try identity(parent) == identity(step.parent) else { throw conflict(step.patch.path) }
            }
        }
    }

    private func actualPath(_ fd: Int32, name: String) throws -> String {
        var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let rc = bytes.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return Int32(-1) }
            return fcntl(fd, F_GETPATH, address)
        }
        guard rc == 0 else { throw io(name) }
        return PathKey.child(String(cString: bytes), name)
    }

    private func revert(_ step: Applied) throws {
        let dir = step.parent, name = step.name, path = step.patch.path
        _ = try checkFile(dir, name, expected: step.patch.replacement, path: path, matchVersion: false)
        if let backup = step.backup {
            let flags = step.patch.replacement == nil ? RENAME_EXCL : RENAME_SWAP
            try rename(dir, from: backup, to: name, flags: flags, path: path)
            if flags == RENAME_SWAP {
                do {
                    _ = try checkFile(dir, backup, expected: step.patch.replacement, path: path, matchVersion: false)
                    guard unlinkat(dir, backup, 0) == 0 else { throw io(path) }
                } catch { throw ChangeActionError("副本保留于 \((try? actualPath(dir, name: backup)) ?? backup)。") }
            }
        } else {
            let temp = temporaryName()
            try rename(dir, from: name, to: temp, flags: RENAME_EXCL, path: path)
            do { _ = try checkFile(dir, temp, expected: step.patch.replacement, path: path, matchVersion: false) }
            catch {
                guard renameatx_np(dir, temp, dir, name, UInt32(RENAME_EXCL)) == 0 else {
                    throw ChangeActionError("在回滚时检测到后续修改，副本保留于 \((try? actualPath(dir, name: temp)) ?? temp)。")
                }
                throw error
            }
            guard unlinkat(dir, temp, 0) == 0 else { throw io(path) }
        }
    }

    private func place(_ data: Data, patch: Patch, parent: Int32, name: String) throws -> String? {
        let path = patch.path, temp = temporaryName()
        let fd = openat(parent, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw io(path) }
        var keep = false
        defer { close(fd); if !keep { _ = unlinkat(parent, temp, 0) } }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try file.write(contentsOf: data)
        if patch.current != nil {
            let original = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard original >= 0 else { throw conflict(path) }
            defer { close(original) }
            guard fcopyfile(original, fd, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)) == 0 else { throw io(path) }
        }
        guard fchmod(fd, mode_t(patch.mode & 0o777)) == 0, fsync(fd) == 0 else { throw io(path) }
        if patch.current == nil {
            try rename(parent, from: temp, to: name, flags: RENAME_EXCL, path: path)
            keep = true // The temporary name no longer belongs to us.
            return nil
        }
        try rename(parent, from: temp, to: name, flags: RENAME_SWAP, path: path)
        keep = true
        do { _ = try checkFile(parent, temp, expected: patch.current, path: path) }
        catch {
            guard (try? checkFile(parent, name, expected: patch.replacement, path: path, matchVersion: false)) != nil,
                  renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP)) == 0 else {
                throw ChangeActionError("\(path) 发生冲突。原文件保留于 \(temp)，请手动检查。")
            }
            keep = false
            throw error
        }
        return temp
    }

    private func rename(_ dir: Int32, from: String, to: String, flags: Int32, path: String) throws {
        guard renameatx_np(dir, from, dir, to, UInt32(flags)) == 0 else { throw io(path) }
    }

    private func text(from file: FileState?, path: String) throws -> Data? {
        guard let file else { return nil }
        guard let content = file.text else { throw ChangeActionError("\(path) 缺少可还原的文本快照。") }
        let data = Data(content.utf8)
        guard digest(SHA256.hash(data: data)) == file.hash else { throw ChangeActionError("\(path) 的文本快照不完整。") }
        return data
    }

    private func checkTree(_ directory: Int32, prefix: String, expected: [String: FileState],
                           directories: Set<String>, found: inout Set<String>) throws {
        let copy = dup(directory)
        guard copy >= 0 else { throw io(prefix) }
        guard let handle = fdopendir(copy) else { close(copy); throw io(prefix) }
        defer { closedir(handle) }
        while true {
            errno = 0
            guard let entry = readdir(handle) else { if errno != 0 { throw io(prefix) }; break }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { raw -> String? in
                guard let pointer = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return nil }
                return String(validatingCString: pointer)
            }
            guard let name else { throw conflict(prefix) }
            if name == "." || name == ".." { continue }
            let path = prefix.isEmpty ? name : prefix + "/" + name
            if let state = expected[path] {
                _ = try checkFile(directory, name, expected: state, path: path)
                found.insert(path)
            } else if directories.contains(path) {
                let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw conflict(path) }
                defer { close(child) }
                try checkTree(child, prefix: path, expected: expected, directories: directories, found: &found)
            } else { throw ChangeActionError("目录包含未记录的内容：\(path)。没有移除任何文件。") }
        }
    }

    private func checkFile(_ directory: Int32, _ name: String, expected: FileState?, path: String, matchVersion: Bool = true) throws -> UInt16? {
        var status = stat()
        if fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT, expected == nil { return nil }
            throw conflict(path)
        }
        guard let expected, status.st_mode & S_IFMT == S_IFREG, status.st_nlink == 1 else { throw conflict(path) }
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw conflict(path) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var before = stat(), after = stat(), named = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
              before.st_size == expected.size, expected.permissions.map({ $0 == before.st_mode & 0o777 }) ?? true else { throw conflict(path) }
        if matchVersion {
            let modified = Date(timeIntervalSince1970: Double(before.st_mtimespec.tv_sec) + Double(before.st_mtimespec.tv_nsec) / 1e9)
            guard modified == expected.modified, expected.identity.map({ $0 == FileIdentity(before) }) ?? true else { throw conflict(path) }
        }
        var sha = SHA256(), read: Int64 = 0
        while let bytes = try file.read(upToCount: 128 * 1024), !bytes.isEmpty {
            read += Int64(bytes.count)
            guard read <= expected.size else { throw conflict(path) }
            sha.update(data: bytes)
        }
        guard fstat(fd, &after) == 0, fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              after.st_ino == named.st_ino, after.st_dev == named.st_dev, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              read == expected.size, digest(sha.finalize()) == expected.hash else { throw conflict(path) }
        return before.st_mode & 0o777
    }

    private func withDirectory<T>(_ path: String, _ work: (Int32) throws -> T) throws -> T {
        guard path.hasPrefix("/"), path != "/" else { throw conflict(path) }
        let components = try parts(String(path.dropFirst()))
        let root = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0 else { throw io(path) }
        defer { close(root) }
        return try walk(root, components[...], path: path, work)
    }

    private func withParent<T>(_ root: Int32, of path: String, _ work: (Int32, String) throws -> T) throws -> T {
        let components = try parts(path)
        return try walk(root, components.dropLast(), path: path) { try work($0, components[components.count - 1]) }
    }

    private func walk<T>(_ start: Int32, _ components: ArraySlice<String>, path: String, _ work: (Int32) throws -> T) throws -> T {
        var current = start
        defer { if current != start { close(current) } }
        for component in components {
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw conflict(path) }
            if current != start { close(current) }; current = next
        }
        return try work(current)
    }

    private func parts(_ path: String) throws -> [String] {
        let components = path.components(separatedBy: "/")
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else { throw conflict(path) }
        return components
    }
    private func identity(_ fd: Int32) throws -> FileIdentity {
        var info = stat(); guard fstat(fd, &info) == 0 else { throw io("Skill") }; return FileIdentity(info)
    }
    private func temporaryName() -> String { ".busted-\(UUID().uuidString).tmp" }
    private func digest(_ value: SHA256.Digest) -> String { value.map { String(format: "%02x", $0) }.joined() }
    private func conflict(_ path: String) -> ChangeActionError { .init("\(path) 已变化或不是安全的本地路径。请查看最新变更。") }
    private func io(_ path: String) -> ChangeActionError { .init("无法写入 \(path)：\(String(cString: strerror(errno)))") }
}
