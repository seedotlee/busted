import Foundation
import XCTest
@testable import BustedCore

final class ChangesTests: XCTestCase {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    func skill(_ path: String, body: String, sources: [String] = ["shared"]) -> Skill {
        Skill(path: path, name: (path as NSString).lastPathComponent, summary: "", instruction: "SKILL.md",
              mounts: sources.map { Mount(sourceID: $0, label: $0, color: "blue", path: "/\($0)/demo", isLink: $0 != "shared") },
              files: ["SKILL.md": FileState(hash: body, size: Int64(body.utf8.count), modified: date, text: body)])
    }
    func snapshot(_ skills: [Skill], sources: Set<String> = ["shared"]) -> Snapshot {
        var result = Snapshot(); result.skills = Dictionary(uniqueKeysWithValues: skills.map { ($0.path, $0) }); result.sourceIDs = sources
        return result
    }
    func changes(_ old: Snapshot, _ new: Snapshot, offline: Bool = false) -> [Change] {
        Reconciler.changes(from: old, to: new, at: date, batchID: UUID(), offline: offline)
    }
    func testAtomicReplaceYieldsOneCoreChange() throws {
        let old = snapshot([skill("/demo", body: "one\nremove\n")])
        let new = snapshot([skill("/demo", body: "one\nadd\nextra\n")])
        let rows = changes(old, new)
        XCTAssertEqual(rows.map(\.kind), [.core])
        XCTAssertEqual(rows.first?.files.first?.stats, DiffStats(added: 2, removed: 1))
    }
    func testMountAndContentInOneBatch() {
        let rows = changes(snapshot([skill("/demo", body: "1")], sources: ["shared", "trae"]),
                           snapshot([skill("/demo", body: "2", sources: ["shared", "trae"])], sources: ["shared", "trae"]))
        XCTAssertEqual(rows.map(\.kind), [.core])
        XCTAssertEqual(rows.first?.agents, ["shared", "trae"])
        XCTAssertEqual(rows.first?.mountsAfter.count, 2)
    }
    func testAmbiguousRenameIsNotCollapsed() {
        let rows = changes(snapshot([skill("/foo", body: "1"), skill("/bar", body: "1")]), snapshot([skill("/baz", body: "1")]))
        XCTAssertEqual(rows.filter { $0.kind == .removed }.count, 2)
        XCTAssertEqual(rows.filter { $0.kind == .added }.count, 1)
    }
    func testUniqueRenameIsCollapsed() {
        XCTAssertEqual(changes(snapshot([skill("/foo", body: "1")]), snapshot([skill("/bar", body: "1")])).map(\.kind), [.moved])
    }
    func testInaccessibleSnapshotProducesNoDeletion() {
        let state = snapshot([skill("/demo", body: "1")])
        XCTAssertTrue(changes(state, state).isEmpty)
    }
    func testRebaselineSourceDoesNotHideOtherSources() {
        let from = snapshot([skill("/one", body: "1")])
        let to = snapshot([skill("/one", body: "2"), skill("/new", body: "hello", sources: ["project"])], sources: ["shared", "project"])
        XCTAssertEqual(changes(from, to).map(\.kind), [.core])
    }
    func testSourceRemovalDoesNotProduceRemovalEvent() {
        let from = snapshot([skill("/one", body: "1")])
        XCTAssertTrue(changes(from, snapshot([], sources: [])).isEmpty)
    }
}

final class DiffTests: XCTestCase {
    func testDiffLineNumbersAndFinalNewline() {
        let diff = TextDiff.make(old: "a\nb\n", new: "a\nc", path: "SKILL.md")
        XCTAssertEqual(diff.stats, DiffStats(added: 1, removed: 1))
        XCTAssertEqual(diff.rows.first?.oldLine, 1)
        XCTAssertEqual(diff.rows.last?.newLine, 2)
        XCTAssertTrue(diff.unified.contains("\\ No newline at end of file"))
    }
    func testTerminalNewlineAloneIsAChange() {
        XCTAssertEqual(TextDiff.make(old: "a\n", new: "a", path: "file").stats, DiffStats(added: 1, removed: 1))
    }
    func testUnavailableText() {
        let metadata = FileState(hash: "abc", size: 5, modified: .distantPast, text: nil)
        let text = FileState(hash: "xyz", size: 4, modified: .distantPast, text: "foo\n")
        XCTAssertNil(FileChange(path: "x.md", before: metadata, after: text).diff)
        XCTAssertEqual(FileChange(path: "x.md", before: nil, after: text).diff?.stats.added, 1)
    }
    func testLargeDiffHasBoundedWork() {
        let old = String(repeating: "a\n", count: 30_000)
        let new = String(repeating: "b\n", count: 30_000)
        let result = TextDiff.make(old: old, new: new, path: "large.txt")
        XCTAssertTrue(result.coarse)
        XCTAssertEqual(result.stats, DiffStats(added: 30_000, removed: 30_000))
    }
    func testFindsUnchangedIslands() {
        let result = TextDiff.make(old: "prev\nkeep\nmoved\nlast\n", new: "fresh\nkeep\nlast\nnew\n", path: "file")
        XCTAssertEqual(result.stats, DiffStats(added: 2, removed: 2))
        XCTAssertEqual(result.rows.filter { $0.kind == .context }.map(\.text), ["keep", "last"])
    }
}
