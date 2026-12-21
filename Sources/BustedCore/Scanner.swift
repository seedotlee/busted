import CryptoKit
import Darwin
import Foundation

public struct Scanner {
    public init() {}

    public func scan(sources: [WatchSource], rules: IgnoreRules = .init(), previous: Snapshot = .init(),
                     dirtyPaths: Set<String>? = nil) -> ScanResult {
        var result = ScanResult()
        var mounts: [String: [Mount]] = [:]
        let oldMounts = Dictionary(grouping: previous.skills.values.flatMap { skill in skill.mounts.map { (skill.path, $0) } }, by: { $0.1.path })

        func observe(_ path: String) {
            result.interests.insert(path)
            if let ancestor = FileLookup.watchAncestor(path) { result.watchPaths.insert(ancestor) }
        }
        func observeLink(_ path: String) {
            if let target = FileLookup.linkTarget(path) {
                let absolute = target.hasPrefix("/") ? target : PathKey.child(PathKey.parent(path), target)
                var probe = absolute
                // Resolve every available prefix so FSEvents paths can be compared in physical form.
                while probe != "/", !probe.isEmpty {
                    if let ancestor = FileLookup.watchAncestor(probe), case .found = FileLookup.resolve(probe) {
                        let suffix = absolute.dropFirst(probe.count)
                        observe(ancestor + suffix)
                        return
                    }
                    probe = PathKey.parent(probe)
                }
                observe(absolute)
            }
        }
        func preserve(_ source: WatchSource, under path: String) {
            for (entry, items) in oldMounts where PathKey.contains(path, entry) {
                for (canonical, mount) in items where mount.sourceID == source.id {
                    mounts[canonical, default: []].append(mount)
                    observe(canonical)
                }
            }
            for issue in previous.issues.values where issue.mount.sourceID == source.id && PathKey.contains(path, issue.id) {
                result.snapshot.issues[issue.id] = issue
                observeLink(issue.id)
            }
        }
        func register(_ root: String, source: WatchSource) -> SourceStatus {
            let canonical: String
            switch FileLookup.resolve(root) {
            case .missing:
                if source.waiting || previous.sourceIDs.contains(source.id) { observe(root); observeLink(root) }
                return .missing
            case .inaccessible, .cycle:
                observe(root); preserve(source, under: root)
                result.diagnostics.append("无法访问监控目录：\(root)")
                return .inaccessible
            case .found(let path): canonical = path
            }
            guard FileLookup.mode(canonical) == S_IFDIR else { observe(root); return .missing }
            observe(root); observe(canonical)
            let children: [String]
            do { children = try FileLookup.children(canonical) } catch {
                preserve(source, under: root)
                result.diagnostics.append("无法读取监控目录：\(root)")
                return .inaccessible
            }
            for name in children where !name.hasPrefix(".") || name == ".system" {
                let entry = PathKey.child(root, name)
                let physicalEntry = PathKey.child(canonical, name)
                let mode = FileLookup.mode(physicalEntry)
                let isLink = mode == S_IFLNK
                guard (mode == S_IFDIR || isLink), !rules.ignores(name, directory: true) else { continue }
                let mount = Mount(sourceID: source.id, label: source.label, color: source.color, path: entry, isLink: isLink)
                if isLink { observeLink(physicalEntry) }
                let resolution = FileLookup.resolve(physicalEntry)
                if case .found(let target) = resolution {
                    if FileLookup.mode(target) == S_IFDIR {
                        observe(target)
                        mounts[target, default: []].append(mount)
                    }
                } else if isLink {
                    let kind: LinkIssue.Kind
                    switch resolution {
                    case .cycle: kind = .cycle
                    case .missing: kind = .dangling
                    default: kind = .inaccessible; preserve(source, under: entry)
                    }
                    result.snapshot.issues[entry] = LinkIssue(mount: mount, destination: FileLookup.linkTarget(physicalEntry) ?? "", kind: kind)
                } else if case .inaccessible = resolution {
                    preserve(source, under: entry)
                }
            }
            return .watching
        }

        for source in sources {
            guard source.enabled else { result.sourceStatuses[source.id] = .disabled; continue }
            let root = PathKey.normalize(source.path)
            if source.waiting || previous.sourceIDs.contains(source.id) || source.isPluginPattern { result.snapshot.sourceIDs.insert(source.id) }
            guard source.isPluginPattern else {
                let status = register(root, source: source)
                result.sourceStatuses[source.id] = status
                if status == .watching || status == .inaccessible { result.snapshot.sourceIDs.insert(source.id) }
                continue
            }
            observe(root)
            switch FileLookup.resolve(root) {
            case .found(let path) where FileLookup.mode(path) == S_IFDIR:
                observe(path)
                do {
                    let statuses = try FileLookup.children(path).filter { !$0.hasPrefix(".") }.compactMap { name -> SourceStatus? in
                        let plugin = PathKey.child(path, name)
                        let mode = FileLookup.mode(plugin)
                        guard mode == S_IFDIR || mode == S_IFLNK else { return nil }
                        return register(PathKey.child(PathKey.child(root, name), "skills"), source: source)
                    }
                    result.sourceStatuses[source.id] = statuses.contains(.inaccessible) ? .inaccessible : (statuses.contains(.watching) ? .watching : .missing)
                } catch {
                    preserve(source, under: root)
                    result.sourceStatuses[source.id] = .inaccessible
                    result.diagnostics.append("无法读取插件目录：\(root)")
                }
            case .inaccessible, .cycle:
                preserve(source, under: root); result.sourceStatuses[source.id] = .inaccessible
            default: result.sourceStatuses[source.id] = .missing
            }
        }

        for (path, items) in mounts {
            let entries = Array(Set(items)).sorted { $0.id < $1.id }
            if var old = previous.skills[path], let dirtyPaths,
               !dirtyPaths.contains(where: { dirty in
                   PathKey.overlaps(path, dirty) || entries.contains { PathKey.overlaps($0.path, dirty) }
               }) {
                old.mounts = entries; result.snapshot.skills[path] = old; continue
            }
            do {
                if let skill = try scanSkill(path, mounts: entries, rules: rules) { result.snapshot.skills[path] = skill }
            } catch {
                // Atomic replacements or transient permissions must not become fictitious removals.
                if var old = previous.skills[path] { old.mounts = entries; result.snapshot.skills[path] = old }
                result.diagnostics.append("未完成扫描，保留原快照：\(path)")
            }
        }
        return result
    }

    private func scanSkill(_ path: String, mounts: [Mount], rules: IgnoreRules) throws -> Skill? {
        let children = try FileLookup.children(path)
        let candidates = children.filter { $0.caseInsensitiveCompare("SKILL.md") == .orderedSame && FileLookup.mode(PathKey.child(path, $0)) == S_IFREG }
        guard let instruction = candidates.contains("SKILL.md") ? "SKILL.md" : candidates.first else { return nil }
        var files: [String: FileState] = [:]
        var pending: [(String, [String])] = [("", children)]
        while let (parent, entries) = pending.popLast() {
            for name in entries {
                let relative = parent.isEmpty ? name : PathKey.child(parent, name)
                let absolute = PathKey.child(path, relative)
                switch FileLookup.mode(absolute) {
                case S_IFDIR where !rules.ignores(relative, directory: true):
                    pending.append((relative, try FileLookup.children(absolute)))
                case S_IFREG where relative == instruction || !rules.ignores(relative, directory: false):
                    files[relative] = try fileState(absolute, text: relative == instruction || supportsText(name))
                case nil where !rules.ignores(relative, directory: false):
                    throw CocoaError(.fileReadUnknown)
                default: break
                }
            }
        }
        let metadata = Frontmatter.read(files[instruction]?.text ?? "")
        return Skill(path: path, name: metadata["name"] ?? (path as NSString).lastPathComponent,
                     summary: metadata["description"] ?? "", instruction: instruction, mounts: mounts, files: files,
                     identity: FileIdentity.directory(at: path))
    }

    private func supportsText(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["md", "markdown", "txt", "py", "sh", "bash", "zsh", "fish", "js", "mjs", "ts", "tsx", "jsx", "json", "yaml", "yml", "toml", "ini", "xml", "html", "css", "swift", "rb", "go", "rs", "java", "c", "h", "cpp", "csv", "sql", "rst", "conf", "svg", "plist"].contains(ext)
            || ["Makefile", "Dockerfile", "README", "LICENSE"].contains(name)
    }

    private func fileState(_ path: String, text: Bool) throws -> FileState {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        let limit = 512 * 1024
        var sha = SHA256()
        var content: Data? = text && before.st_size <= limit ? Data() : nil
        var size: Int64 = 0
        while let chunk = try file.read(upToCount: 128 * 1024), !chunk.isEmpty {
            sha.update(data: chunk); size += Int64(chunk.count)
            if size <= limit { content?.append(chunk) } else { content = nil }
        }
        guard fstat(fd, &after) == 0, size == after.st_size, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        else { throw CocoaError(.fileReadUnknown) }
        let modified = Date(timeIntervalSince1970: Double(after.st_mtimespec.tv_sec) + Double(after.st_mtimespec.tv_nsec) / 1e9)
        let hash = sha.finalize().map { String(format: "%02x", $0) }.joined()
        let value = content.flatMap { $0.contains(0) ? nil : String(data: $0, encoding: .utf8) }
        return FileState(hash: hash, size: size, modified: modified, text: value, permissions: after.st_mode & 0o777, identity: FileIdentity(after))
    }
}

private enum Frontmatter {
    static func read(_ text: String) -> [String: String] {
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) else { return [:] }
        var result: [String: String] = [:]
        for i in 1..<end {
            let line = lines[i]
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            guard key == "name" || key == "description" else { continue }
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("|") || value.hasPrefix(">") {
                let separator = value.hasPrefix(">") ? " " : "\n"
                value = lines[(i + 1)..<end].prefix { $0.hasPrefix(" ") || $0.hasPrefix("\t") }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: separator)
            } else if value.hasPrefix("\""), let decoded = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) {
                value = decoded
            } else if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
                value = value.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
            } else if let comment = value.range(of: " #") {
                value = String(value[..<comment.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            if !value.isEmpty { result[key] = value }
        }
        return result
    }
}
