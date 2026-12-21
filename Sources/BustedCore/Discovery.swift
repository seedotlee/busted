import Darwin
import Foundation

public enum SourceCatalog {
    public static func presets(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [WatchSource] {
        let entries: [(String, String, String)] = [
            (".agents/skills", "Shared", "mint"), (".claude/skills", "Claude Code", "orange"),
            (".codex/skills", "Codex", "blue"), (".gemini/config/skills", "Gemini / Antigravity", "purple"),
            (".gemini/config/plugins", "Gemini Plugins", "purple"), (".trae/skills", "Trae", "pink"),
            (".cursor/skills", "Cursor", "indigo"), (".windsurf/skills", "Windsurf", "teal"),
            (".codeium/windsurf/skills", "Windsurf", "teal"), (".config/opencode/skills", "OpenCode", "yellow"),
            (".opencode/skills", "OpenCode", "yellow"), (".copilot/skills", "Copilot", "green"),
            (".gemini/antigravity-cli/builtin/skills", "Antigravity 内置", "gray")
        ]
        return entries.map { relative, label, color in
            let plugin = label == "Gemini Plugins"
            return WatchSource(path: home.appendingPathComponent(relative).path, label: label, color: color,
                               enabled: label != "Antigravity 内置", waiting: plugin, preset: true, isPluginPattern: plugin)
        }
    }
}

public struct IgnoreRules: Codable, Equatable {
    public static let defaults = [".DS_Store", "._*", "*.swp", "*.swo", "*~", "*.tmp", "*.part", "#*#", ".*.swp",
                                  ".git/", "node_modules/", "__pycache__/", "*.pyc", ".venv/", ".pytest_cache/", ".cache/",
                                  ".gec-cli-install.json", "*.lock", ".skills-lock.json"]
    public var ignoreSystem = true
    public var globs = defaults
    public init() {}

    public func ignores(_ relative: String, directory: Bool) -> Bool {
        let leaf = relative.split(separator: "/").last.map(String.init) ?? relative
        if ignoreSystem && leaf == ".system" { return true }
        return globs.contains { raw in
            let dirOnly = raw.hasSuffix("/")
            guard !dirOnly || directory else { return false }
            let pattern = dirOnly ? String(raw.dropLast()) : raw
            guard !pattern.isEmpty else { return false }
            let candidate = pattern.contains("/") ? relative : leaf
            if fnmatch(pattern, candidate, 0) == 0 { return true }
            return pattern.hasPrefix("**/") && fnmatch(String(pattern.dropFirst(3)), candidate, 0) == 0
        }
    }
}

enum FileLookup {
    enum Resolution { case found(String), missing, cycle, inaccessible }

    static func resolve(_ path: String) -> Resolution {
        guard let pointer = realpath(path, nil) else {
            switch errno {
            case ENOENT, ENOTDIR: return .missing
            case ELOOP: return .cycle
            default: return .inaccessible
            }
        }
        defer { free(pointer) }
        return .found(String(cString: pointer))
    }

    static func mode(_ path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    static func watchAncestor(_ path: String) -> String? {
        var candidate = path
        while !candidate.isEmpty {
            if case .found(let canonical) = resolve(candidate), mode(canonical) == S_IFDIR { return canonical }
            if candidate == "/" { return nil }
            candidate = PathKey.parent(candidate)
        }
        return nil
    }

    static func children(_ directory: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
    }

    static func linkTarget(_ path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }
}