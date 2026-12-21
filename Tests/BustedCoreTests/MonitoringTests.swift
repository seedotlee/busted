import Foundation
import XCTest
@testable import BustedCore

final class DebounceTests: XCTestCase {
    func testDebounceBoundedAtTenSeconds() {
        let first = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(Debounce.deadline(first: first, last: first.addingTimeInterval(9.5), seconds: 2), first.addingTimeInterval(10))
    }
    func testDebounceRestartsSlidingWindow() {
        let first = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(Debounce.deadline(first: first, last: first.addingTimeInterval(1.5), seconds: 2), first.addingTimeInterval(3.5))
    }
}

final class BatchPolicyTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private func rows(offline: Bool) -> [Change] {
        let mount = Mount(sourceID: "src", label: "Shared", color: "blue", path: "/target/demo", isLink: false)
        var initial = Snapshot(); initial.sourceIDs = ["src"]
        var latest = initial
        for name in ["a", "b"] {
            let path = "/target/\(name)"
            latest.skills[path] = Skill(path: path, name: name, summary: "", instruction: "SKILL.md", mounts: [mount], files: [:])
        }
        return Reconciler.changes(from: initial, to: latest, at: date, batchID: UUID(), offline: offline)
    }
    func testOfflinePolicyYieldsOneSummary() throws {
        var preferences = NotificationPreferences()
        let events = rows(offline: true)
        let summary = try XCTUnwrap(BatchPolicy.notification(for: events, preferences: preferences, at: date))
        XCTAssertEqual(summary.batchID, events.first?.batchID)
        XCTAssertEqual(summary.count, 2)
        XCTAssertTrue(summary.offline)
        preferences.offline = false
        XCTAssertNil(BatchPolicy.notification(for: events, preferences: preferences, at: date))
    }
    func testMuteExpiresAndSilentModeAlwaysSuppresses() {
        var preferences = NotificationPreferences()
        let events = rows(offline: false)
        preferences.mutedUntil = ["/target/a": date.addingTimeInterval(1)]
        XCTAssertEqual(BatchPolicy.notification(for: events, preferences: preferences, at: date)?.count, 1)
        XCTAssertEqual(BatchPolicy.notification(for: events, preferences: preferences, at: date.addingTimeInterval(1))?.count, 2)
        preferences.level = .quiet
        XCTAssertNil(BatchPolicy.notification(for: events, preferences: preferences, at: date))
    }
    func testCoreModeIncludesScriptsButNotReferenceEdits() {
        let file = FileState(hash: "new", size: 1, modified: date, text: "x")
        let mount = Mount(sourceID: "src", label: "Shared", color: "blue", path: "/target/a", isLink: false)
        let a = Skill(path: "/target/a", name: "a", summary: "", instruction: "SKILL.md", mounts: [mount], files: ["SKILL.md": file])
        var old = Snapshot(); old.sourceIDs = ["src"]; old.skills[a.path] = a
        var preferences = NotificationPreferences(); preferences.level = .core
        for (path, shouldNotify) in [("references/help.md", false), ("scripts/run.sh", true)] {
            var new = old; new.skills[a.path]?.files[path] = file
            let changes = Reconciler.changes(from: old, to: new)
            XCTAssertEqual(BatchPolicy.notification(for: changes, preferences: preferences, at: date) != nil, shouldNotify)
        }
    }
}

final class FileMonitoringTests: XCTestCase {
    func testExpiredFullPauseIsReturnedForRemovalOnlyAfterRebaselining() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let skill = root.appendingPathComponent("skills/demo")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("now\n".utf8).write(to: skill.appendingPathComponent("SKILL.md"))
        let expired = PauseState(until: .now.addingTimeInterval(-2), stopMonitoring: true)
        var settings = MonitoringSettings(sources: [WatchSource(path: skill.deletingLastPathComponent().path, label: "Test")])
        settings.pause = expired
        let ready = expectation(description: "retired pause")
        let service = MonitorService(settings: settings, database: root.appendingPathComponent("store/db.sqlite"), delivery: .global()) { update in
            if update.lastScan != nil {
                XCTAssertEqual(update.completedPause, expired)
                XCTAssertEqual(update.snapshot.skills.count, 1)
                XCTAssertTrue(update.history.isEmpty)
                ready.fulfill()
            }
        }
        defer { service.close() }
        service.request(reason: .initial)
        wait(for: [ready], timeout: 6)
    }

    func testRestartProducesOneOfflineBatchFromSQLite() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let tools = root.appendingPathComponent("tools")
        let skill = tools.appendingPathComponent("demo")
        let appData = root.appendingPathComponent("data/history.sqlite")
        try fm.createDirectory(at: skill, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = skill.appendingPathComponent("SKILL.md")
        try Data("old\n".utf8).write(to: file)
        let settings = MonitoringSettings(sources: [WatchSource(path: tools.path, label: "Test")])
        let baseline = expectation(description: "silent baseline")
        let first = MonitorService(settings: settings, database: appData, delivery: .global()) { update in
            if update.lastScan != nil {
                XCTAssertTrue(update.history.isEmpty)
                XCTAssertNil(update.notification)
                baseline.fulfill()
            }
        }
        first.request(reason: .initial)
        wait(for: [baseline], timeout: 6)
        first.close()
        try Data("new\n".utf8).write(to: file, options: .atomic)
        let offline = expectation(description: "offline batch")
        let restart = MonitorService(settings: settings, database: appData, delivery: .global()) { update in
            if let notice = update.notification {
                XCTAssertTrue(notice.offline)
                XCTAssertEqual(notice.count, 1)
                XCTAssertEqual(update.history.count, 1)
                XCTAssertTrue(update.history.first?.offline == true)
                XCTAssertEqual(update.history.first?.files.first?.after?.text, "new\n")
                offline.fulfill()
            }
        }
        defer { restart.close() }
        restart.request(reason: .initial)
        wait(for: [offline], timeout: 6)
    }

    func testFSEventsFiltersUnrelatedPathsWhenWatchingAncestor() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = MonitoringSettings(sources: [WatchSource(path: root.appendingPathComponent("pending").path, label: "Test")])
        let initial = expectation(description: "initial scan")
        let unrelated = expectation(description: "no change from sibling")
        unrelated.isInverted = true
        var count = 0
        let service = MonitorService(settings: settings, database: root.appendingPathComponent("data/history.sqlite"), delivery: DispatchQueue(label: "test.delivery")) { update in
            if update.lastScan != nil {
                count += 1
                if count == 1 { initial.fulfill() }
                else { unrelated.fulfill() }
            }
        }
        service.request(reason: .initial)
        wait(for: [initial], timeout: 6)
        defer { service.close() }
        try Data("outside".utf8).write(to: root.appendingPathComponent("unrelated.txt"))
        wait(for: [unrelated], timeout: 2.8)
    }
    func testFSEventsCatchesAtomicExternalWrite() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = DispatchQueue(label: "busted.tests.events")
        let monitor = FSEventMonitor(queue: queue)
        let seen = expectation(description: "file event for atomic save")
        seen.assertForOverFulfill = false
        let canonical = try XCTUnwrap(realpath(root.path, nil)); defer { free(canonical) }
        let path = String(cString: canonical)
        let file = PathKey.child(path, "SKILL.md")
        try Data("before".utf8).write(to: URL(fileURLWithPath: file))
        queue.sync { XCTAssertTrue(monitor.replace(paths: [path]) { signal in if signal.paths.contains(file) { seen.fulfill() } }) }
        defer { queue.sync { monitor.stop() } }
        try Data("after".utf8).write(to: URL(fileURLWithPath: file), options: .atomic)
        wait(for: [seen], timeout: 6)
    }
}
