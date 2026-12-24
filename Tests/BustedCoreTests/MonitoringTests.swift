import Foundation
import SQLite3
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
    func testRemovalReconcilesBeforeRehashingAnUnrelatedSkill() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let tools = root.appendingPathComponent("skills")
        let sibling = tools.appendingPathComponent("existing/SKILL.md")
        let candidate = tools.appendingPathComponent("candidate")
        try fm.createDirectory(at: sibling.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data("before\n".utf8).write(to: sibling)
        let moved = root.appendingPathComponent("fixture-trash")
        let executor = ChangeActionExecutor { url in
            try fm.moveItem(at: url, to: moved)
            try Data("after\n".utf8).write(to: sibling)
        }
        let baseline = expectation(description: "silent initial baseline")
        let addition = expectation(description: "tracked addition")
        let removal = expectation(description: "successful file action completes after publishing removal")
        let manualScan = expectation(description: "unrelated content recorded on later scan")
        var latest = MonitorUpdate()
        var added: Change?
        let service = MonitorService(settings: MonitoringSettings(sources: [WatchSource(path: tools.path, label: "Test")]),
                                     database: root.appendingPathComponent("data/history.sqlite"), changeExecutor: executor) { update in
            if latest.lastScan == nil, update.lastScan != nil { baseline.fulfill() }
            if added == nil, let change = update.history.first(where: { $0.name == "candidate" && $0.kind == .added }) {
                added = change; addition.fulfill()
            }
            if !latest.history.contains(where: { $0.name == "existing" && $0.kind == .core }),
               update.history.contains(where: { $0.name == "existing" && $0.kind == .core }) { manualScan.fulfill() }
            latest = update
        }
        defer { service.close() }
        service.request(reason: .initial)
        wait(for: [baseline], timeout: 5)
        try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
        try Data("candidate\n".utf8).write(to: candidate.appendingPathComponent("SKILL.md"))
        service.request(reason: .manual)
        wait(for: [addition], timeout: 5)
        let action = try XCTUnwrap(ChangeAction.forChange(try XCTUnwrap(added)))
        service.previewAction(action) { result in
            guard case .success(let preview) = result else { XCTFail("could not preview removal: \(result)"); removal.fulfill(); return }
            service.performAction(action, preview: preview) { result in
                if case .failure(let error) = result { XCTFail("removal failed: \(error)") }
                XCTAssertTrue(fm.fileExists(atPath: moved.path))
                XCTAssertEqual(Set(latest.history.filter { $0.name == "candidate" }.map(\.kind)), [.added, .removed])
                XCTAssertEqual(latest.snapshot.skills.values.first { $0.name == "existing" }?.files["SKILL.md"]?.text, "before\n")
                XCTAssertFalse(latest.snapshot.skills.values.contains { $0.name == "candidate" })
                removal.fulfill()
            }
        }
        wait(for: [removal], timeout: 5)
        service.request(reason: .manual)
        wait(for: [manualScan], timeout: 5)
        XCTAssertEqual(latest.snapshot.skills.values.first { $0.name == "existing" }?.files["SKILL.md"]?.text, "after\n")
    }

    func testRemovalRetriesReconciliationAfterTransientDatabaseLock() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let tools = root.appendingPathComponent("skills")
        let candidate = tools.appendingPathComponent("candidate")
        let database = root.appendingPathComponent("data/history.sqlite")
        try fm.createDirectory(at: tools, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var lock: OpaquePointer?
        defer { sqlite3_close(lock) }
        let executor = ChangeActionExecutor { url in
            guard sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
            try fm.moveItem(at: url, to: root.appendingPathComponent("fixture-trash"))
        }
        let baseline = expectation(description: "initial baseline")
        let addition = expectation(description: "tracked addition")
        let failedScan = expectation(description: "reported reconciliation failure")
        let retried = expectation(description: "removal recorded without an explicit rescan")
        retried.assertForOverFulfill = false
        var initial = false
        var added: Change?
        // Keep normal listening, but debounce later filesystem signals beyond this test.
        var settings = MonitoringSettings(sources: [WatchSource(path: tools.path, label: "Test")])
        settings.debounceSeconds = 10
        let service = MonitorService(settings: settings, database: database, changeExecutor: executor) { update in
            if !initial, update.lastScan != nil { initial = true; baseline.fulfill() }
            if added == nil, let item = update.history.first(where: { $0.kind == .added }) { added = item; addition.fulfill() }
            if update.history.contains(where: { $0.kind == .removed }) { retried.fulfill() }
        }
        defer { service.close() }
        service.request(reason: .initial)
        wait(for: [baseline], timeout: 5)
        XCTAssertEqual(sqlite3_open_v2(database.path, &lock, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil), SQLITE_OK)
        try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
        try Data("candidate\n".utf8).write(to: candidate.appendingPathComponent("SKILL.md"))
        service.request(reason: .manual)
        wait(for: [addition], timeout: 5)
        let action = try XCTUnwrap(ChangeAction.forChange(try XCTUnwrap(added)))
        service.previewAction(action) { result in
            guard case .success(let preview) = result else { XCTFail("could not preview removal: \(result)"); failedScan.fulfill(); return }
            service.performAction(action, preview: preview) { result in
                if case .success = result { XCTFail("reported success without persisting the removal") }
                XCTAssertFalse(fm.fileExists(atPath: candidate.path))
                XCTAssertEqual(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil), SQLITE_OK)
                failedScan.fulfill()
            }
        }
        wait(for: [failedScan, retried], timeout: 8, enforceOrder: true)
    }

    func testRestoreReportsWhenAnotherFilePreventsReconciliation() throws {
        try XCTSkipIf(geteuid() == 0, "The fixture relies on file read permissions")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let tools = root.appendingPathComponent("skills")
        let skill = tools.appendingPathComponent("candidate")
        let instruction = skill.appendingPathComponent("SKILL.md")
        let unreadable = skill.appendingPathComponent("references.md")
        try fm.createDirectory(at: skill, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data("before\n".utf8).write(to: instruction)
        let executor = ChangeActionExecutor { url in
            try fm.moveItem(at: url, to: root.appendingPathComponent("fixture-trash"))
            try Data("not readable\n".utf8).write(to: unreadable)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        }
        let baseline = expectation(description: "initial baseline")
        let modification = expectation(description: "tracked modification")
        let restored = expectation(description: "restore completed with a reconciliation error")
        var initial = false
        var edited: Change?
        let service = MonitorService(settings: MonitoringSettings(sources: [WatchSource(path: tools.path, label: "Test")]),
                                     database: root.appendingPathComponent("data/history.sqlite"), changeExecutor: executor) { update in
            if !initial, update.lastScan != nil { initial = true; baseline.fulfill() }
            if edited == nil, let item = update.history.first(where: { $0.kind == .core }) { edited = item; modification.fulfill() }
        }
        defer { service.close() }
        service.request(reason: .initial)
        wait(for: [baseline], timeout: 5)
        try Data("after\n".utf8).write(to: instruction)
        service.request(reason: .manual)
        wait(for: [modification], timeout: 5)
        let action = try XCTUnwrap(ChangeAction.forChange(try XCTUnwrap(edited)))
        service.previewAction(action) { result in
            guard case .success(let preview) = result else { XCTFail("could not preview restore: \(result)"); restored.fulfill(); return }
            service.performAction(action, preview: preview) { result in
                XCTAssertEqual(try? String(contentsOf: instruction, encoding: .utf8), "before\n")
                guard case .failure(let error) = result else {
                    XCTFail("reported success even though the restored Skill could not be rescanned")
                    restored.fulfill(); return
                }
                XCTAssertTrue(error.localizedDescription.contains("动态"))
                restored.fulfill()
            }
        }
        wait(for: [restored], timeout: 5)
    }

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
