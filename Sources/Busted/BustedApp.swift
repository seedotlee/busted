import AppKit
import BustedCore
import SwiftUI

@main
struct BustedApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var model: AppModel!
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var preferences: NSWindow?
    private var detail: NSWindow?
    private weak var pendingFocus: NSWindow?
    private var fixture: URL?
    private var observers: [NSObjectProtocol] = []
    private var popoverMouseMonitors: [Any] = []
    private var windowShortcutMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--smoke-test"), args.indices.contains(index + 1) {
            fixture = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        }
        model = AppModel(fixture: fixture)
        model.onVisualChange = { [weak self] in self?.paintStatus() }
        model.onDetail = { [weak self] changes, initial in self?.showDetail(changes, initial: initial) }
        model.onPreferences = { [weak self] in self?.showPreferences() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        installMainMenu()
        windowShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handleWindowShortcut(event) == true }
            return handled ? nil : event
        }
        // Keep the popover open for inline panel actions; dismiss on outside clicks or when opening another window.
        popover.behavior = .applicationDefined
        popover.delegate = self
        popover.contentSize = NSSize(width: 410, height: 550)
        popover.contentViewController = NSHostingController(rootView: PopoverView(model: model))
        paintStatus()
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.service.willSleep() }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.service.request(reason: .wake); self?.model.refreshPermission() }
        })
        if let fixture { runSmoke(fixture) }
        model.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model?.refreshPermission()
        let window = pendingFocus
        pendingFocus = nil
        if let window, window.isVisible, !window.isMiniaturized { window.makeKeyAndOrderFront(nil) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopPopoverMouseMonitors()
        if let windowShortcutMonitor { NSEvent.removeMonitor(windowShortcutMonitor) }
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        model?.service.close()
    }

    private func installMainMenu() {
        let menu = NSMenu()
        func addMenu(_ title: String) -> NSMenu {
            let submenu = NSMenu(title: title)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            menu.addItem(item)
            menu.setSubmenu(submenu, for: item)
            return submenu
        }
        let application = addMenu("Busted")
        application.addItem(withTitle: "退出 Busted", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = addMenu("文件")
        file.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = addMenu("编辑")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = addMenu("窗口")
        window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.mainMenu = menu
        NSApp.windowsMenu = window
    }

    func popoverWillShow(_ notification: Notification) {
        stopPopoverMouseMonitors()
        // An accessory app can receive outside clicks both in its own windows and in another app.
        let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mouseDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.dismissPopoverIfOutside(event) }
            return event
        }) { popoverMouseMonitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mouseDown, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closePopoverFromOutsideClick() }
        }) { popoverMouseMonitors.append(monitor) }
    }

    func popoverDidClose(_ notification: Notification) {
        stopPopoverMouseMonitors()
        model.cancelActivityOperation()
    }

    private func closePopoverImmediately() {
        guard popover.isShown else { return }
        // On macOS 26/27 an animated close leaves the status-bar-level popover window visible during fade-out.
        let previousAnimates = popover.animates
        popover.animates = false
        popover.close()
        popover.animates = previousAnimates
    }

    private func closePopoverFromOutsideClick() {
        pendingFocus = nil
        closePopoverImmediately()
    }

    private func stopPopoverMouseMonitors() {
        for monitor in popoverMouseMonitors { NSEvent.removeMonitor(monitor) }
        popoverMouseMonitors.removeAll()
    }

    private func dismissPopoverIfOutside(_ event: NSEvent) {
        guard popover.isShown else { return }
        let panel = popover.contentViewController?.view.window
        var clickedDetail: NSWindow?
        var window = event.window
        while let current = window {
            if current === panel {
                pendingFocus = nil
                return
            }
            if current === detail { clickedDetail = current }
            window = current.parent
        }
        if let button = statusItem.button, let buttonWindow = button.window, event.window === buttonWindow,
           button.bounds.contains(button.convert(event.locationInWindow, from: nil)) {
            return // The status button toggles on mouse-up; do not close and reopen it.
        }
        if let clickedDetail {
            closePopoverImmediately()
            show(clickedDetail)
            return
        }
        closePopoverFromOutsideClick()
    }

    private func handleWindowShortcut(_ event: NSEvent) -> Bool {
        // As a menu-bar accessory, native menu dispatch isn't always available.
        let modifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        guard event.modifierFlags.intersection(modifiers) == .command,
              let window = event.window ?? NSApp.keyWindow, window === detail || window === preferences,
              window.isVisible, window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "w": if !event.isARepeat { window.performClose(nil) }
        case "m": if !event.isARepeat { window.performMiniaturize(nil) }
        default: return false
        }
        return true
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown { closePopoverImmediately() }
        else { model.refreshPermission(); popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }

    private func paintStatus() {
        guard let button = statusItem?.button, let model else { return }
        let icon: StatusIcon = model.paused ? .paused : model.alert ? .warning : .monitoring
        button.image = icon.image(unreadDot: model.unread > 0 && !model.settings.showCount)
        button.imagePosition = .imageLeading
        button.title = model.settings.showCount && model.unread > 0 ? " \(min(999, model.unread))" : ""
        button.toolTip = "Busted · \(model.statusLabel) · \(model.unread) 条未读"
        button.setAccessibilityLabel(button.toolTip ?? "Busted")
    }

    private func showDetail(_ changes: [Change], initial: UUID?) {
        let preferredScreen = popover.contentViewController?.view.window?.screen ?? statusItem.button?.window?.screen
        closePopoverImmediately()
        let defaultSize = NSSize(width: 860, height: 580)
        let isNew = detail == nil
        let current = detail ?? makeWindow(title: "Busted · 变更详情", size: defaultSize, minimum: NSSize(width: 640, height: 410))
        let contentSize = isNew ? defaultSize : current.contentLayoutRect.size
        let host = NSHostingController(rootView: DetailView(model: model, changes: changes, initial: initial))
        // AppKit owns the window size; the asynchronous SwiftUI content must not shrink it to its fitting size.
        host.sizingOptions = []
        current.contentViewController = host
        current.setContentSize(contentSize)
        if isNew { center(current, on: preferredScreen) }
        detail = current
        show(current)
    }

    private func showPreferences() {
        let preferredScreen = popover.contentViewController?.view.window?.screen ?? statusItem.button?.window?.screen
        closePopoverImmediately()
        if preferences == nil {
            let window = makeWindow(title: "Busted · 设置", size: NSSize(width: 680, height: 510), minimum: NSSize(width: 600, height: 460))
            window.contentViewController = NSHostingController(rootView: PreferencesView(model: model))
            center(window, on: preferredScreen)
            preferences = window
        }
        if let preferences { show(preferences) }
    }

    private func makeWindow(title: String, size: NSSize, minimum: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title; window.isReleasedWhenClosed = false; window.contentMinSize = minimum; window.center()
        return window
    }

    private func center(_ window: NSWindow, on screen: NSScreen?) {
        guard let visible = (screen ?? window.screen ?? NSScreen.main)?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        let x = visible.minX + max(0, (visible.width - size.width) / 2)
        let y = visible.minY + max(0, (visible.height - size.height) * 0.6)
        window.setFrameOrigin(NSPoint(x: floor(x), y: floor(y)))
    }

    private func activateApplication() {
        // Menu-bar accessory apps cannot rely solely on cooperative NSApp.activate() when another app is frontmost.
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        NSApp.activate()
    }

    private func show(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.level = .normal
        pendingFocus = NSApp.isActive ? nil : window
        activateApplication()
        window.makeKeyAndOrderFront(nil)
        if !window.isKeyWindow { window.orderFrontRegardless() }
    }

    private func runSmoke(_ fixture: URL) {
        var wrote = false
        func finish(_ text: String) {
            try? text.write(to: fixture.appendingPathComponent("result"), atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
        model.onUpdate = { [weak self] update in
            guard let self, update.lastScan != nil else { return }
            if !wrote {
                guard update.snapshot.skills.count == 1, update.history.isEmpty else { finish("FAIL: initial scan was not a silent baseline"); return }
                guard let image = statusItem.button?.image, popover.contentViewController != nil else {
                    finish("FAIL: missing menu bar or popover"); return
                }
                guard image.isTemplate, image.representations.contains(where: { $0 is NSCustomImageRep }),
                      image.size == NSSize(width: 18, height: 18) else {
                    finish("FAIL: expected the compact Busted template icon in the menu bar"); return
                }
                wrote = true
                do { try "# Changed\nextra\n".write(to: fixture.appendingPathComponent("skills/demo/SKILL.md"), atomically: true, encoding: .utf8) }
                catch { finish("FAIL: \(error.localizedDescription)") }
            } else if let first = update.history.first {
                guard update.history.count == 1, first.kind == .core, first.files.first?.stats == DiffStats(added: 2, removed: 1) else {
                    finish("FAIL: expected one core-change diff"); return
                }
                model.onUpdate = nil
                showPreferences()
                self.checkWindowInteractions(opening: first) { [weak self] failures in
                    guard let self else { return }
                    if !failures.isEmpty { finish("FAIL: " + failures.joined(separator: "; ")); return }
                    self.runRestoreSmoke(first, fixture: fixture, finish: finish)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 14) { [weak self] in
            if self?.model.onUpdate != nil { finish("FAIL: no file change reached the app") }
        }
    }

    private func checkWindowInteractions(opening change: Change, completion: @escaping ([String]) -> Void) {
        // Anchor the real popover to a visible test window: the menu bar can hide items when it is full.
        guard let preferences, let anchor = preferences.contentView else { completion(["missing popover test anchor"]); return }
        popover.show(relativeTo: NSRect(x: 16, y: anchor.bounds.midY, width: 24, height: 24), of: anchor, preferredEdge: .maxX)
        guard popover.isShown else { completion(["menu-bar popover did not open"]); return }
        model.open(change)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, let detail = self.detail, detail.isVisible else { completion(["missing detail window"]); return }
            var failures: [String] = []
            if self.popover.isShown {
                failures.append("opening Diff left the popover open over it")
            }
            if detail.level != .normal {
                failures.append("Diff window level changed to \(detail.level.rawValue)")
            }
            if !detail.canBecomeKey || (NSApp.isActive && !detail.isKeyWindow) {
                failures.append("opening Diff did not give it keyboard focus")
            }
            let size = detail.contentLayoutRect.size
            if size.width < 800 || size.height < 500 { failures.append("Diff window opened at \(size)") }
            if let split = detail.contentView.flatMap(self.findSplitView) {
                let panes = split.arrangedSubviews.map(\.frame.size)
                if panes.count != 2 || (panes.last?.width ?? 0) < 375 || (panes.last?.height ?? 0) < 300 {
                    failures.append("Diff pane is clipped: \(panes)")
                }
            } else { failures.append("Diff window is missing the two-pane layout") }
            self.checkOpenPopover(detail: detail, preferences: preferences, anchor: anchor) { completion(failures + $0) }
        }
    }

    private func findSplitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        return view.subviews.lazy.compactMap { self.findSplitView(in: $0) }.first
    }

    private func checkOpenPopover(detail: NSWindow, preferences: NSWindow, anchor: NSView, completion: @escaping ([String]) -> Void) {
        popover.show(relativeTo: NSRect(x: 16, y: anchor.bounds.midY, width: 24, height: 24), of: anchor, preferredEdge: .maxX)
        guard popover.isShown else { completion(["menu-bar popover did not reopen"]); return }
        func mouseDown(in window: NSWindow) -> NSEvent? {
            NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 1, y: 1), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let inDetail = mouseDown(in: detail), let outside = mouseDown(in: preferences),
              let commandW = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: detail.windowNumber,
                                              context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13) else {
            completion(["could not create a window interaction event"]); return
        }
        NSApp.sendEvent(inDetail)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            var failures: [String] = []
            if self.popover.isShown { failures.append("clicking Diff did not dismiss the popover") }
            if !detail.isVisible { failures.append("clicking Diff unexpectedly closed it") }
            if detail.level != .normal { failures.append("clicking Diff altered its window level to \(detail.level.rawValue)") }
            if NSApp.isActive && !detail.isKeyWindow { failures.append("clicking Diff did not focus it") }
            NSApp.sendEvent(commandW)
            if detail.isVisible { failures.append("Command-W did not close detail window") }
            if !preferences.isVisible { failures.append("Command-W closed the wrong window") }
            self.popover.show(relativeTo: NSRect(x: 16, y: anchor.bounds.midY, width: 24, height: 24), of: anchor, preferredEdge: .maxX)
            if !self.popover.isShown {
                failures.append("menu-bar popover did not reopen for outside-click check")
            } else {
                NSApp.sendEvent(outside)
                if self.popover.isShown { failures.append("outside click did not dismiss popover") }
            }
            completion(failures)
        }
    }

    private func runRestoreSmoke(_ first: Change, fixture: URL, finish: @escaping (String) -> Void) {
        guard let action = ChangeAction.forChange(first) else { finish("FAIL: no restore action for core change"); return }
        model.service.previewAction(action) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let preview = try? result.get(), preview.files == ["SKILL.md"] else { finish("FAIL: no SKILL.md in restore preview"); return }
                self.model.service.performAction(action, preview: preview) { [weak self] completed in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let file = fixture.appendingPathComponent("skills/demo/SKILL.md")
                        guard (try? completed.get()) != nil,
                              (try? String(contentsOf: file, encoding: .utf8)) == "# Baseline\n",
                              self.model.state.history.count == 2, self.model.state.history.contains(where: { $0.id == first.id }) else {
                            finish("FAIL: restore did not preserve the original history and text"); return
                        }
                        self.runRemovalSmoke(fixture, finish: finish)
                    }
                }
            }
        }
    }

    private func runRemovalSmoke(_ fixture: URL, finish: @escaping (String) -> Void) {
        let candidate = fixture.appendingPathComponent("skills/demo-added")
        model.onUpdate = { [weak self] update in
            guard let self, let added = update.history.first(where: { $0.name == "demo-added" && $0.kind == .added }),
                  let action = ChangeAction.forChange(added) else { return }
            self.model.onUpdate = nil
            guard let anchor = self.preferences?.contentView else { finish("FAIL: missing popover test anchor"); return }
            self.popover.show(relativeTo: NSRect(x: 16, y: anchor.bounds.midY, width: 24, height: 24), of: anchor, preferredEdge: .maxX)
            guard self.popover.isShown else { finish("FAIL: activity panel did not open"); return }
            let modalCheck = Timer(timeInterval: 0.05, repeats: true) { timer in
                MainActor.assumeIsolated {
                    if NSApp.modalWindow != nil {
                        timer.invalidate()
                        try? "FAIL: removal opened an app-modal alert".write(to: fixture.appendingPathComponent("result"), atomically: true, encoding: .utf8)
                        NSApp.abortModal()
                        DispatchQueue.main.async { NSApp.terminate(nil) }
                    }
                }
            }
            RunLoop.main.add(modalCheck, forMode: .modalPanel)
            self.model.requestChangeAction(action)
            self.awaitSmoke("missing in-panel removal confirmation", finish: finish, until: {
                if case .confirm(.files) = self.model.activityOperation { return true }
                return false
            }) {
                modalCheck.invalidate()
                guard self.popover.isShown, FileManager.default.fileExists(atPath: candidate.path) else {
                    finish("FAIL: panel closed or Skill removed before confirmation"); return
                }
                self.closePopoverImmediately()
                self.model.confirmActivityOperation()
                guard self.model.activityOperation == nil, FileManager.default.fileExists(atPath: candidate.path) else {
                    finish("FAIL: dismissing the panel did not cancel an unconfirmed removal"); return
                }
                self.popover.show(relativeTo: NSRect(x: 16, y: anchor.bounds.midY, width: 24, height: 24), of: anchor, preferredEdge: .maxX)
                self.model.requestChangeAction(action)
                self.awaitSmoke("missing second in-panel confirmation", finish: finish, until: {
                    if case .confirm(.files) = self.model.activityOperation { return true }
                    return false
                }) {
                    self.model.confirmActivityOperation()
                    guard case .running(.files) = self.model.activityOperation else { finish("FAIL: removal has no progress state"); return }
                    self.awaitSmoke("no removal result", finish: finish, until: { !self.model.activityActionBusy }) {
                        let recorded = self.model.state.history.filter { $0.name == "demo-added" }.map(\.kind)
                        guard case .feedback(_, isError: false) = self.model.activityOperation, self.popover.isShown,
                              !FileManager.default.fileExists(atPath: candidate.path), Set(recorded) == [.added, .removed],
                              !self.model.state.snapshot.skills.values.contains(where: { $0.name == "demo-added" }) else {
                            finish("FAIL: removal did not refresh activity and inventory in the open panel"); return
                        }
                        self.runClearActivitySmoke(fixture, finish: finish)
                    }
                }
            }
        }
        do {
            try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
            try "# New fixture\n".write(to: candidate.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        } catch { finish("FAIL: \(error.localizedDescription)") }
    }

    private func runClearActivitySmoke(_ fixture: URL, finish: @escaping (String) -> Void) {
        let before = model.state.snapshot
        let history = model.state.history.map(\.id)
        model.requestClearActivity()
        guard case .confirm(.clearHistory) = model.activityOperation, model.state.history.map(\.id) == history else {
            finish("FAIL: clearing history did not wait for confirmation"); return
        }
        model.cancelActivityOperation()
        guard model.activityOperation == nil, model.state.history.map(\.id) == history else {
            finish("FAIL: cancelling clear changed history"); return
        }
        model.requestClearActivity()
        model.confirmActivityOperation()
        awaitSmoke("no clear history result", finish: finish, until: { !self.model.activityActionBusy }) {
            guard case .feedback(_, isError: false) = self.model.activityOperation,
                  self.popover.isShown, self.model.state.history.isEmpty, self.model.state.snapshot == before,
                  (try? String(contentsOf: fixture.appendingPathComponent("skills/demo/SKILL.md"), encoding: .utf8)) == "# Baseline\n" else {
                finish("FAIL: clearing history closed the panel or changed the baseline or Skill files"); return
            }
            do {
                let store = try Store(url: fixture.appendingPathComponent("history.sqlite"))
                guard try store.history().isEmpty, try store.loadSnapshot() == before else {
                    finish("FAIL: clearing history did not preserve the persisted baseline"); return
                }
            } catch { finish("FAIL: reading history after clear: \(error)"); return }
            finish("PASS: window shortcuts, outside dismissal, live FSEvents, inline removal and clear history")
        }
    }

    private func awaitSmoke(_ failure: String, finish: @escaping (String) -> Void,
                            until condition: @escaping () -> Bool, then next: @escaping () -> Void) {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        func check() {
            if condition() { next() }
            else if ProcessInfo.processInfo.systemUptime >= deadline { finish("FAIL: \(failure)") }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { check() } }
        }
        check()
    }
}