import Darwin
import Foundation
import XCTest
@testable import BustedCore

final class ChangeActionTests: XCTestCase {
    private var root: URL!
    private var skills: URL { root.appendingPathComponent("skills") }
    private var target: URL { skills.appendingPathComponent("demo") }
    private var sources: [WatchSource] { [WatchSource(path: skills.path, label: "Shared")] }
    private var executor: ChangeActionExecutor {
        ChangeActionExecutor { [root] source in
            try FileManager.default.moveItem(at: source, to: root!.appendingPathComponent(UUID().uuidString))
        }
    }

    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("busted-action-\(UUID())")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let resolved = try XCTUnwrap(realpath(tmp.path, nil)); defer { free(resolved) }
        root = URL(fileURLWithPath: String(cString: resolved))
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    @discardableResult private func put(_ text: String, _ path: String = "SKILL.md") throws -> URL {
        let url = target.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
    private func scan() -> Snapshot { Scanner().scan(sources: sources).snapshot }
    private func action(after old: Snapshot) throws -> ChangeAction {
        let event = try XCTUnwrap(Reconciler.changes(from: old, to: scan()).first)
        return try XCTUnwrap(ChangeAction.forChange(event))
    }

    func testRemovalMovesWithoutErasingEvent() throws {
        let old = scan(); try put("hello\n")
        let added = scan(), action = try action(after: old)
        let executor = ChangeActionExecutor(trash: { [root] url in
            try FileManager.default.moveItem(at: url, to: root!.appendingPathComponent("test-trash"))
        })
        let store = try Store(url: root.appendingPathComponent("db/history.sqlite"))
        try store.commit(snapshot: added, changes: [action.change], retention: .init())
        XCTAssertEqual(try executor.preview(action, sources: sources).path, target.path)
        try executor.perform(action, sources: sources)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("test-trash/SKILL.md"), encoding: .utf8), "hello\n")
        let next = scan()
        try store.commit(snapshot: next, changes: Reconciler.changes(from: added, to: next), retention: .init())
        XCTAssertEqual(Set(try store.history().map(\.kind)), [.added, .removed])
    }

    func testRemovalRefusesIgnoredContentAndChangesAfterPreview() throws {
        let old = scan(); try put("hello\n")
        let action = try action(after: old)
        let executor = ChangeActionExecutor(trash: { _ in XCTFail("Should not move anything") })
        _ = try executor.preview(action, sources: sources)
        let ignored = try put("new", ".DS_Store")
        XCTAssertThrowsError(try executor.perform(action, sources: sources))
        try FileManager.default.removeItem(at: ignored)
        try put("edited\n")
        XCTAssertThrowsError(try executor.perform(action, sources: sources))
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("SKILL.md"), encoding: .utf8), "edited\n")
    }

    func testRemovalRefusesIdenticalReinstall() throws {
        let old = scan(); let file = try put("same bytes")
        let action = try action(after: old)
        let original = root.appendingPathComponent("original")
        try FileManager.default.moveItem(at: target, to: original)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: original.appendingPathComponent("SKILL.md"), to: file)
        let executor = ChangeActionExecutor(trash: { _ in XCTFail("Must not move a replacement") })
        XCTAssertThrowsError(try executor.perform(action, sources: sources))
    }

    func testRemovalRefusesNestedSourceEvenIfItWasIncludedInTheOriginalRecord() throws {
        let old = scan(); try put("root"); try put("nested", "vendor/child/SKILL.md")
        let action = try action(after: old)
        let executor = ChangeActionExecutor(trash: { _ in XCTFail("Must not move nested source") })
        let all = sources + [WatchSource(path: target.appendingPathComponent("vendor").path, label: "Nested")]
        XCTAssertThrowsError(try executor.perform(action, sources: all))
    }

    func testRestorePreservesExtendedAttributesAndOriginalFileIsRecoverable() throws {
        try put("before"); let old = scan(); let file = try put("after")
        let action = try action(after: old)
        let tag = [UInt8]("test tag".utf8)
        XCTAssertEqual(tag.withUnsafeBytes { setxattr(file.path, "com.busted.test", $0.baseAddress, $0.count, 0, 0) }, 0)
        let saved = root.appendingPathComponent("recovery")
        let executor = ChangeActionExecutor(trash: { try FileManager.default.moveItem(at: $0, to: saved) })
        try executor.perform(action, sources: sources)
        XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "after")
        XCTAssertEqual(getxattr(file.path, "com.busted.test", nil, 0, 0, 0), tag.count)
    }

    func testRemovalRefusesNewMountInConfiguredDisabledSource() throws {
        let old = scan(); try put("hello\n")
        let action = try action(after: old)
        let other = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: other.appendingPathComponent("alias"), withDestinationURL: target)
        let executor = ChangeActionExecutor(trash: { _ in XCTFail("Should not move shared folder") })
        let all = sources + [WatchSource(path: other.path, label: "Other", enabled: false)]
        XCTAssertThrowsError(try executor.perform(action, sources: all))
    }

    func testRestoreReversesOnlySelectedRecordAndPreservesModes() throws {
        try put("old\n")
        let script = try put("old script", "scripts/run.sh")
        XCTAssertEqual(chmod(script.path, 0o751), 0)
        let old = scan()
        try put("new\n")
        try FileManager.default.removeItem(at: script)
        let added = try put("extra\n", "references/new.md")
        let action = try action(after: old)
        let later = try put("unrelated", "later.txt")
        let preview = try executor.preview(action, sources: sources)
        XCTAssertEqual(Set(preview.files), ["SKILL.md", "scripts/run.sh", "references/new.md"])
        try executor.perform(action, sources: sources)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("SKILL.md"), encoding: .utf8), "old\n")
        XCTAssertEqual(try String(contentsOf: script, encoding: .utf8), "old script")
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue, 0o751)
        XCTAssertFalse(FileManager.default.fileExists(atPath: added.path))
        XCTAssertEqual(try String(contentsOf: later, encoding: .utf8), "unrelated")
    }

    func testRestoreRefusesLaterEditBeforeAnyWrite() throws {
        try put("old instruction")
        let file = try put("old", "reference.md")
        let old = scan()
        try put("new instruction"); try put("new", "reference.md")
        let action = try action(after: old)
        let executor = ChangeActionExecutor()
        _ = try executor.preview(action, sources: sources)
        try put("newer", "reference.md")
        XCTAssertThrowsError(try executor.perform(action, sources: sources))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "newer")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("SKILL.md"), encoding: .utf8), "new instruction")
    }

    func testRestoreRefusesIntermediateSymlinkAndLeavesOutsideFile() throws {
        try put("instruction")
        let nested = try put("before", "refs/note.md")
        let old = scan()
        try put("after", "refs/note.md")
        let action = try action(after: old)
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.moveItem(at: nested.deletingLastPathComponent(), to: outside)
        try FileManager.default.createSymbolicLink(at: target.appendingPathComponent("refs"), withDestinationURL: outside)
        XCTAssertThrowsError(try ChangeActionExecutor().perform(action, sources: sources))
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("note.md"), encoding: .utf8), "after")
    }

    func testRestoreRefusesBinaryEvenWithTextInSameEvent() throws {
        try put("old core")
        let binary = try put("old", "asset.bin")
        let old = scan()
        try put("new core")
        try Data([0, 1, 2]).write(to: binary)
        let action = try action(after: old)
        XCTAssertThrowsError(try ChangeActionExecutor().preview(action, sources: sources))
        XCTAssertThrowsError(try ChangeActionExecutor().perform(action, sources: sources))
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("SKILL.md"), encoding: .utf8), "new core")
    }

    func testCancelledOrStalePreviewDoesNotChangeFiles() throws {
        try put("old"); let old = scan(); let file = try put("new")
        let action = try action(after: old)
        let executor = ChangeActionExecutor()
        _ = try executor.preview(action, sources: sources)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
        XCTAssertThrowsError(try executor.perform(action, sources: []))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
    }
}
