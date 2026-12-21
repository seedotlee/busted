import Darwin
import Foundation

public struct FileIdentity: Codable, Equatable {
    private let device: Int32
    private let inode: UInt64
    private let createdSeconds: Int64
    private let createdNanoseconds: Int64

    init(_ stat: stat) {
        device = stat.st_dev; inode = stat.st_ino
        createdSeconds = Int64(stat.st_birthtimespec.tv_sec)
        createdNanoseconds = Int64(stat.st_birthtimespec.tv_nsec)
    }

    static func directory(at path: String) -> FileIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return FileIdentity(info)
    }
}

public struct WatchSource: Codable, Identifiable, Equatable {
    public var id: String
    public var path: String
    public var label: String
    public var color: String
    public var enabled: Bool
    public var waiting: Bool
    public var preset: Bool
    public var isPluginPattern: Bool

    public init(id: String? = nil, path: String, label: String, color: String = "blue",
                enabled: Bool = true, waiting: Bool = true, preset: Bool = false, isPluginPattern: Bool = false) {
        self.id = id ?? path; self.path = path; self.label = label; self.color = color
        self.enabled = enabled; self.waiting = waiting; self.preset = preset; self.isPluginPattern = isPluginPattern
    }
}

public struct Mount: Codable, Hashable, Identifiable {
    public var id: String { sourceID + "\u{0}" + path }
    public let sourceID: String
    public let label: String
    public let color: String
    public let path: String
    public let isLink: Bool
}

public struct FileState: Codable, Equatable {
    public let hash: String
    public let size: Int64
    public let modified: Date
    public let text: String?
    public var permissions: UInt16? = nil
    public var identity: FileIdentity? = nil
}

public struct Skill: Codable, Equatable, Identifiable {
    public var id: String { path }
    public let path: String
    public var name: String
    public var summary: String
    public var instruction: String
    public var mounts: [Mount]
    public var files: [String: FileState]
    public var identity: FileIdentity? = nil
    public var modified: Date { files.values.map(\.modified).max() ?? .distantPast }
    public var agents: [String] { Set(mounts.map(\.label)).sorted() }
}

public struct LinkIssue: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable { case dangling, cycle, inaccessible }
    public var id: String { mount.path }
    public let mount: Mount
    public let destination: String
    public let kind: Kind
}

public struct Snapshot: Codable, Equatable {
    public var skills: [String: Skill] = [:]
    public var issues: [String: LinkIssue] = [:]
    public var sourceIDs: Set<String> = []
    public init() {}
}

public enum SourceStatus: String, Codable { case watching, disabled, missing, inaccessible }

public struct ScanResult {
    public var snapshot = Snapshot()
    public var watchPaths: Set<String> = []
    public var interests: Set<String> = []
    public var sourceStatuses: [String: SourceStatus] = [:]
    public var diagnostics: [String] = []
}

public enum PathKey {
    public static func normalize(_ path: String) -> String {
        (path as NSString).expandingTildeInPath.withoutTrailingSlash
    }
    public static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    public static func child(_ path: String, _ name: String) -> String { (path as NSString).appendingPathComponent(name) }
    public static func contains(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }
    public static func overlaps(_ a: String, _ b: String) -> Bool { contains(a, b) || contains(b, a) }
}

private extension String {
    var withoutTrailingSlash: String {
        var result = self
        while result.count > 1 && result.hasSuffix("/") { result.removeLast() }
        return result
    }
}
