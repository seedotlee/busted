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
        // Opening a detail window changes focus without a new click. Dismiss only on an outside click.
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

    func applicationDidBecomeActive(_ notification: Notification) { model?.refreshPermission() }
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
            MainActor.assumeIsolated { self?.popover.close() }
        }) { popoverMouseMonitors.append(monitor) }
    }

    func popoverDidClose(_ notification: Notification) { stopPopoverMouseMonitors() }

    private func stopPopoverMouseMonitors() {
        for monitor in popoverMouseMonitors { NSEvent.removeMonitor(monitor) }
        popoverMouseMonitors.removeAll()
    }

    private func dismissPopoverIfOutside(_ event: NSEvent) {
        guard popover.isShown else { return }
        let panel = popover.contentViewController?.view.window
        var window = event.window
        while let current = window {
            if current === panel { return }
            window = current.parent
        }
        if let button = statusItem.button, let buttonWindow = button.window, event.window === buttonWindow,
           button.bounds.contains(button.convert(event.locationInWindow, from: nil)) {
            return // The status button toggles on mouse-up; do not close and reopen it.
        }
        popover.close()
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
        if popover.isShown { popover.performClose(nil) }
        else { model.refreshPermission(); popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }

    private func paintStatus() {
        guard let button = statusItem?.button, let model else { return }
        let name = model.paused ? "pause.circle" : model.alert ? "exclamationmark.shield" : "scope"
        let glyph = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        let hasDot = model.unread > 0 && !model.paused && !model.settings.showCount
        let icon = hasDot ? NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            glyph?.draw(in: NSRect(x: 0, y: 1, width: 16, height: 16))
            NSColor.labelColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: 15, y: 12, width: 4.5, height: 4.5)).fill()
            return true
        } : glyph
        icon?.isTemplate = true
        button.image = icon
        button.imagePosition = .imageLeading
        button.title = model.settings.showCount && model.unread > 0 ? " \(min(999, model.unread))" : ""
        button.toolTip = "Busted · \(model.statusLabel) · \(model.unread) 条未读"
        button.setAccessibilityLabel(button.toolTip ?? "Busted")
    }

    private func showDetail(_ changes: [Change], initial: UUID?) {
        let defaultSize = NSSize(width: 860, height: 580)
        let isNew = detail == nil
        let current = detail ?? makeWindow(title: "Busted · 变更详情", size: defaultSize, minimum: NSSize(width: 640, height: 410))
        let contentSize = isNew ? defaultSize : current.contentLayoutRect.size
        let host = NSHostingController(rootView: DetailView(model: model, changes: changes, initial: initial))
        // AppKit owns the window size; the asynchronous SwiftUI content must not shrink it to its fitting size.
        host.sizingOptions = []
        current.contentViewController = host
        current.setContentSize(contentSize)
        if isNew { current.center() }
        detail = current
        show(current)
    }

    private func showPreferences() {
        popover.performClose(nil)
        if preferences == nil {
            let window = makeWindow(title: "Busted · 设置", size: NSSize(width: 680, height: 510), minimum: NSSize(width: 600, height: 460))
            window.contentViewController = NSHostingController(rootView: PreferencesView(model: model))
            preferences = window
        }
        if let preferences { show(preferences) }
    }

    private func makeWindow(title: String, size: NSSize, minimum: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title; window.isReleasedWhenClosed = false; window.contentMinSize = minimum; window.center()
        return window
    }

    private func show(_ window: NSWindow) { NSApp.activate(); window.makeKeyAndOrderFront(nil) }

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
                guard statusItem.button?.image != nil, popover.contentViewController != nil else { finish("FAIL: missing menu bar or popover"); return }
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
        popover.animates = false
        popover.show(relativeTo: NSRect(x: 16, y: anchor.bounds.midY, width: 24, height: 24), of: anchor, preferredEdge: .maxX)
        guard popover.isShown else { completion(["menu-bar popover did not open"]); return }
        model.open(change)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, let detail = self.detail, detail.isVisible else { completion(["missing detail window"]); return }
            var failures: [String] = []
            let size = detail.contentLayoutRect.size
            if size.width < 800 || size.height < 500 { failures.append("Diff window opened at \(size)") }
            if let split = detail.contentView.flatMap(self.findSplitView) {
                let panes = split.arrangedSubviews.map(\.frame.size)
                if panes.count != 2 || (panes.last?.width ?? 0) < 375 || (panes.last?.height ?? 0) < 300 {
                    failures.append("Diff pane is clipped: \(panes)")
                }
            } else { failures.append("Diff window is missing the two-pane layout") }
            if !self.popover.isShown {
                failures.append("opening Diff dismissed the popover")
                self.popover.show(relativeTo: NSRect(x: 16, y: anchor.bounds.midY, width: 24, height: 24), of: anchor, preferredEdge: .maxX)
            }
            self.checkOpenPopover(detail: detail, preferences: preferences) { completion(failures + $0) }
        }
    }

    private func findSplitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        return view.subviews.lazy.compactMap { self.findSplitView(in: $0) }.first
    }

    private func checkOpenPopover(detail: NSWindow, preferences: NSWindow, completion: @escaping ([String]) -> Void) {
        guard popover.isShown else { completion(["menu-bar popover did not open"]); return }
        guard let mouse = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 1, y: 1), modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: preferences.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
            completion(["could not create test mouse event"]); return
        }
        NSApp.sendEvent(mouse)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            let mouseFailed = self.popover.isShown
            if mouseFailed { self.popover.performClose(nil) }
            self.show(detail)
            guard let commandW = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: detail.windowNumber,
                                                context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13) else {
                completion(["could not create test key event"]); return
            }
            NSApp.sendEvent(commandW)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                var failures: [String] = []
                if mouseFailed { failures.append("outside click did not dismiss popover") }
                if detail.isVisible { failures.append("Command-W did not close detail window") }
                if !preferences.isVisible { failures.append("Command-W closed the wrong window") }
                completion(failures)
            }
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
            self.model.service.previewAction(action) { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let preview = try? result.get() else { finish("FAIL: could not preview removal"); return }
                    self.model.service.performAction(action, preview: preview) { [weak self] completed in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            let recorded = self.model.state.history.filter { $0.name == "demo-added" }.map(\.kind)
                            guard (try? completed.get()) != nil, !FileManager.default.fileExists(atPath: candidate.path),
                                  Set(recorded) == [.added, .removed] else {
                                finish("FAIL: removal did not preserve history or move the fixture"); return
                            }
                            finish("PASS: outside click, Command-W, native windows, live FSEvents, and change actions")
                        }
                    }
                }
            }
        }
        do {
            try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
            try "# New fixture\n".write(to: candidate.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        } catch { finish("FAIL: \(error.localizedDescription)") }
    }
}