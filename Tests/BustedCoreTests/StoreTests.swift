import Foundation
import XCTest
@testable import BustedCore

final class StoreTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDownWithError() throws { if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) } }

    private func fixture(_ date: Date, _ body: String) -> (Snapshot, [Change]) {
        let mount = Mount(sourceID: "shared", label: "Shared", color: "mint", path: "/shared/demo", isLink: false)
        let item = Skill(path: mount.path, name: "demo", summary: "", instruction: "SKILL.md", mounts: [mount],
                         files: ["SKILL.md": FileState(hash: body, size: Int64(body.utf8.count), modified: date, text: body)])
        var initial = Snapshot(); initial.sourceIDs = ["shared"]
        var latest = initial; latest.skills[item.path] = item
        return (latest, Reconciler.changes(from: initial, to: latest, at: date, batchID: UUID(), offline: true))
    }
    func testReopenPreservesBaselineAndHistory() throws {
        let db = root.appendingPathComponent("history.sqlite")
        let date = Date()
        let (snapshot, rows) = fixture(date, "first\n")
        do {
            let store = try Store(url: db)
            XCTAssertNil(try store.loadSnapshot())
            try store.commit(snapshot: snapshot, changes: rows, retention: .init(), now: date)
        }
        let store = try Store(url: db)
        XCTAssertEqual(try store.loadSnapshot(), snapshot)
        let saved = try XCTUnwrap(store.history().first)
        XCTAssertEqual(saved.batchID, rows.first?.batchID)
        XCTAssertEqual(saved.files.first?.after?.text, "first\n")
        try store.markRead(ids: [saved.id]); XCTAssertTrue(try XCTUnwrap(store.history().first).read)
    }
    func testRetentionAndClearKeepBaseline() throws {
        let store = try Store(url: root.appendingPathComponent("history.sqlite"))
        let now = Date()
        let (snapshot, old) = fixture(now.addingTimeInterval(-31 * 86_400), "expired")
        let recent = (0..<201).flatMap { fixture(now.addingTimeInterval(Double(-$0)), "recent \($0)").1 }
        try store.commit(snapshot: snapshot, changes: old + recent, retention: .init(), now: now)
        XCTAssertEqual(try store.history().count, 200)
        XCTAssertFalse(try store.history().contains { $0.files.first?.after?.text == "expired" })
        try store.clearHistory()
        XCTAssertTrue(try store.history().isEmpty)
        XCTAssertEqual(try store.loadSnapshot(), snapshot)
    }
}
