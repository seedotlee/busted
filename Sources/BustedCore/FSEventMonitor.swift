import CoreServices
import Foundation

public struct FileSignal {
    public let paths: Set<String>
    public let requiresFullScan: Bool
    public let rootChanged: Bool
}

/// The queue owns stream replacement, callback delivery, and destruction.
public final class FSEventMonitor {
    private let queue: DispatchQueue
    private var stream: FSEventStreamRef?
    private(set) var roots = Set<String>()
    private var onChange: ((FileSignal) -> Void)?

    public init(queue: DispatchQueue) { self.queue = queue }
    deinit { stop() }

    @discardableResult
    public func replace(paths: Set<String>, force: Bool = false, onChange: @escaping (FileSignal) -> Void) -> Bool {
        let minimal = Set(paths.sorted { $0.count < $1.count }.reduce(into: [String]()) { result, path in
            if !result.contains(where: { PathKey.contains($0, path) }) { result.append(path) }
        })
        self.onChange = onChange
        if !force && roots == minimal { return true }
        stop()
        self.onChange = onChange
        guard !minimal.isEmpty else { return true }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let options = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            let monitor = Unmanaged<FSEventMonitor>.fromOpaque(info).takeUnretainedValue()
            let raw = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue()
            guard let paths = (raw as NSArray) as? [String] else { return }
            let rebuild = UInt32(kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
            let full = rebuild | UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped)
            let meaningful = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemInodeMetaMod | kFSEventStreamEventFlagItemChangeOwner)
            var pathsToScan = Set<String>(), forceScan = false, reset = false
            for index in 0..<min(paths.count, count) {
                if flags[index] & rebuild != 0 { reset = true }
                if flags[index] & full != 0 { forceScan = true }
                if flags[index] & (meaningful | full) != 0 { pathsToScan.insert(paths[index]) }
            }
            if forceScan || !pathsToScan.isEmpty {
                monitor.onChange?(FileSignal(paths: pathsToScan, requiresFullScan: forceScan, rootChanged: reset))
            }
        }
        guard let created = FSEventStreamCreate(nil, callback, &context, minimal.sorted() as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, UInt32(options)) else { return false }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created); FSEventStreamRelease(created); return false
        }
        stream = created; roots = minimal
        return true
    }

    public func stop() {
        if let stream {
            FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        }
        stream = nil; roots = []; onChange = nil
    }
}
