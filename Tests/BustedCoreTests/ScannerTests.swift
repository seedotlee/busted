import Foundation
import XCTest
@testable import BustedCore

final class ScannerTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let canonical = try XCTUnwrap(realpath(root.path, nil))
        defer { free(canonical) }
        root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func make(_ relative: String, _ text: String = "# Demo\n") throws -> URL {
        let file = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }
    func source(_ relative: String, wait: Bool = true) -> WatchSource {
        WatchSource(path: root.appendingPathComponent(relative).path, label: relative, waiting: wait)
    }
    func link(_ relative: String, to target: String) throws -> String {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        return url.path
    }
    func testSharedTargetDeduplicates() throws {
        _ = try make("shared/demo/skill.md", "---\nname: 'Demo Name'\ndescription: >-\n  First line\n  second line\n---\n# hello\n")
        let shared = root.appendingPathComponent("shared/demo").path
        _ = try link("claude/demo", to: "../shared/demo")
        _ = try link("trae/demo", to: shared)
        let scan = Scanner().scan(sources: [source("shared"), source("claude"), source("trae")])
        XCTAssertEqual(scan.snapshot.skills.count, 1)
        let skill = try XCTUnwrap(scan.snapshot.skills[shared])
        XCTAssertEqual(Set(skill.mounts.map(\.label)), ["shared", "claude", "trae"])
        XCTAssertEqual(skill.name, "Demo Name")
        XCTAssertEqual(skill.summary, "First line second line")
    }
    func testExternalTargetRestores() throws {
        let dir = try make("outside/demo/SKILL.md").deletingLastPathComponent()
        let entry = try link("claude/demo", to: dir.path)
        let scanner = Scanner()
        let sources = [source("claude")]
        let first = scanner.scan(sources: sources)
        XCTAssertTrue(first.watchPaths.contains(dir.path))
        try FileManager.default.removeItem(at: dir)
        let deleted = scanner.scan(sources: sources, previous: first.snapshot, dirtyPaths: [dir.path])
        XCTAssertEqual(deleted.snapshot.issues[entry]?.kind, .dangling)
        XCTAssertTrue(deleted.watchPaths.contains(dir.deletingLastPathComponent().path))
        _ = try make("outside/demo/SKILL.md")
        let restored = scanner.scan(sources: sources, previous: deleted.snapshot, dirtyPaths: [dir.path])
        XCTAssertNil(restored.snapshot.issues[entry])
        XCTAssertNotNil(restored.snapshot.skills[dir.path])
        XCTAssertTrue(restored.watchPaths.contains(dir.path))
    }
    func testCyclicLink() throws {
        let path = try link("claude/demo", to: "demo")
        XCTAssertEqual(Scanner().scan(sources: [source("claude")]).snapshot.issues[path]?.kind, .cycle)
    }
    func testPendingSource() throws {
        let source = source("notyet/skills")
        let scanner = Scanner()
        XCTAssertTrue(scanner.scan(sources: [source]).watchPaths.contains(root.path))
        _ = try make("notyet/skills/demo/SKILL.md")
        XCTAssertEqual(scanner.scan(sources: [source]).snapshot.skills.count, 1)
    }
    func testMissingSourceWithoutOptInStaysUnwatchedAfterReconcile() {
        let scanner = Scanner()
        let source = source("notyet/skills", wait: false)
        let first = scanner.scan(sources: [source])
        let second = scanner.scan(sources: [source], previous: first.snapshot)
        XCTAssertTrue(first.watchPaths.isEmpty)
        XCTAssertTrue(second.watchPaths.isEmpty)
    }
    func testInaccessibleTree() throws {
        let dir = try make("claude/demo/SKILL.md").deletingLastPathComponent()
        let scanner = Scanner()
        let sources = [source("claude")]
        let initial = scanner.scan(sources: sources)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        let scan = scanner.scan(sources: sources, previous: initial.snapshot)
        XCTAssertEqual(scan.snapshot.skills[dir.path], initial.snapshot.skills[dir.path])
        XCTAssertFalse(scan.diagnostics.isEmpty)
    }
    func testTemporaryFilesAndLargeFiles() throws {
        let dir = try make("claude/demo/SKILL.md").deletingLastPathComponent()
        _ = try make("claude/demo/.DS_Store")
        _ = try make("claude/demo/__pycache__/keep.md")
        _ = try make("claude/demo/work.swp")
        _ = try make("claude/demo/large.md", String(repeating: "x", count: 512 * 1024 + 1))
        _ = try link("claude/demo/secret.md", to: "/etc/hosts")
        let files = try XCTUnwrap(Scanner().scan(sources: [source("claude")]).snapshot.skills[dir.path]?.files)
        XCTAssertEqual(Set(files.keys), ["SKILL.md", "large.md"])
        XCTAssertNil(files["large.md"]?.text)
        XCTAssertEqual(files["large.md"]?.hash.count, 64)
    }
    func testFindsGeminiPluginsInstalledAfterLaunch() throws {
        let catalog = SourceCatalog.presets(home: root)
        let plugins = try XCTUnwrap(catalog.first { $0.isPluginPattern })
        XCTAssertTrue(Scanner().scan(sources: [plugins]).watchPaths.contains(root.path))
        _ = try make(".gemini/config/plugins/example/skills/demo/SKILL.md")
        XCTAssertEqual(Scanner().scan(sources: [plugins]).snapshot.skills.count, 1)
    }
}
