import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, UNUserNotificationCenterDelegate {
    private let store = Store()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var lastRefresh = Date.distantPast
    private var clickMonitor: Any?
    private let retryDelays: [TimeInterval] = [5, 15, 30]
    private var retries = 0
    private var retry: DispatchWorkItem?
    private var failed = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let data = UserDefaults.standard.data(forKey: "accounts"),
           let saved = try? JSONDecoder().decode([Account].self, from: data) {
            store.accounts = saved
        }

        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateIcon()

        let host = NSHostingController(rootView: UsageView(store: store) { [weak self] in self?.refresh() })
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }

        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.refresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app != .current { self?.popover.performClose(nil) }
        }
        refresh()
    }

    private func watchOutsideClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            guard let self else { return }
            let onIcon = self.item.button?.window?.frame.contains(NSEvent.mouseLocation) ?? false
            if !onIcon { self.popover.performClose(nil) }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    private func refresh() {
        guard !store.refreshing else { return }
        retry?.cancel()
        lastRefresh = Date()
        let entries: [AccountConfig]
        do {
            entries = try loadConfig()
            store.configError = nil
        } catch {
            store.configError = (error as? ConfigError)?.message ?? error.localizedDescription
            updateIcon()
            return
        }
        store.accounts = entries.map { entry in store.accounts.first { $0.name == entry.name } ?? Account(name: entry.name) }
        store.refreshing = true
        failed = false
        updateIcon()
        let group = DispatchGroup()
        for (index, entry) in entries.enumerated() {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let result = fetch(entry)
                DispatchQueue.main.async {
                    self.apply(result, at: index)
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            self.store.refreshing = false
            self.retryIfNeeded()
            if let data = try? JSONEncoder().encode(self.store.accounts) {
                UserDefaults.standard.set(data, forKey: "accounts")
            }
        }
    }

    private func retryIfNeeded() {
        guard failed, retries < retryDelays.count else {
            retries = 0
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelays[retries], execute: work)
        retries += 1
    }

    private func apply(_ new: Account, at index: Int) {
        if new.error != nil {
            failed = true
            // Right after waking there is often no network, so keep quiet until the retries run out.
            if store.accounts[index].limits.isEmpty || retries >= retryDelays.count {
                store.accounts[index].error = new.error
            }
        } else {
            resetEvents(old: store.accounts[index], new: new).forEach(notify)
            store.accounts[index] = new
        }
        updateIcon()
    }

    private func updateIcon() {
        guard store.configError == nil, !store.accounts.isEmpty else {
            item.button?.image = barsIcon([nil, nil, nil])
            item.button?.setAccessibilityLabel(store.configError ?? "Usage")
            return
        }
        item.button?.image = barsIcon(store.accounts.map(\.iconLevel))
        item.button?.setAccessibilityLabel("Usage: " + store.accounts.map {
            "\($0.name) \($0.iconLevel.map(percent) ?? "unknown")"
        }.joined(separator: ", "))
    }

    private func notify(_ event: ResetEvent) {
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    @objc private func clicked() {
        guard let button = item.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            popover.performClose(nil)
            let menu = NSMenu()
            let login = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
            login.target = self
            login.state = SMAppService.mainApp.status == .enabled ? .on : .off
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Usage Bar", action: #selector(NSApplication.terminate), keyEquivalent: "q")
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 6), in: button)
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            if store.configError != nil || Date().timeIntervalSince(lastRefresh) > 15 { refresh() }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            watchOutsideClicks()
            NSApp.activate()
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }
}

signal(SIGPIPE, SIG_IGN)
let arguments = CommandLine.arguments
if arguments.contains("--print") {
    let entries: [AccountConfig]
    do { entries = try loadConfig() } catch {
        print((error as? ConfigError)?.message ?? error.localizedDescription)
        exit(1)
    }
    for account in entries.map(fetch) {
        print(account.name, account.error ?? account.limits.map {
            "\($0.label) \(percent($0.left)) left, resets in \(countdown(to: $0.resetsAt) ?? "?")"
        }.joined(separator: " | "))
    }
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
