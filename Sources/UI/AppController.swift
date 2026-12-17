import AppKit
import Foundation

@MainActor
public final class AppController: NSObject, NSApplicationDelegate {
    private let intervalDefaultsKey = "AnkiNow.reminderIntervalMinutes"
    private let intervalOptions = [5, 15, 30, 60, 0] // 0 = paused

    private var store: (any ReviewStore)!
    private var panelController: FloatingPanelController!
    private var httpServer: LocalHTTPServer?

    private var statusItem: NSStatusItem!
    private var statsMenuItem: NSMenuItem!
    private var intervalMenuItems: [Int: NSMenuItem] = [:]
    private var schedulerTimer: Timer?

    private var reminderIntervalMinutes: Int {
        get {
            if UserDefaults.standard.object(forKey: intervalDefaultsKey) == nil {
                return 15
            }
            return UserDefaults.standard.integer(forKey: intervalDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: intervalDefaultsKey)
        }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let dbURL = SQLiteReviewStore.defaultDatabaseURL()
            store = try SQLiteReviewStore(databaseURL: dbURL, seedIfEmpty: true)
        } catch {
            fatalError("Failed to initialize SQLite store: \(error)")
        }

        panelController = FloatingPanelController(store: store) { [weak self] in
            self?.refreshMenuState()
        }

        startLocalServer()
        setupStatusBar()
        refreshMenuState()
        rescheduleTimer()

        // Pop up a card shortly after launch if anything is due, so the user sees it working right away.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, !self.panelController.isVisible else { return }
            _ = self.panelController.showNextDueCard()
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        schedulerTimer?.invalidate()
        httpServer?.stop()
    }

    // MARK: - Local HTTP Server

    private func startLocalServer() {
        let webRoot = resolveWebRoot()
        let server = LocalHTTPServer(
            store: store,
            webRoot: webRoot,
            port: 48321,
            onCollectionChanged: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.refreshMenuState()
                }
            },
            onTriggerPopup: { [weak self] in
                guard let self = self else { return false }
                var shown = false
                if Thread.isMainThread {
                    shown = MainActor.assumeIsolated {
                        self.panelController.showNextDueCard()
                    }
                } else {
                    DispatchQueue.main.sync {
                        shown = MainActor.assumeIsolated {
                            self.panelController.showNextDueCard()
                        }
                    }
                }
                return shown
            }
        )

        do {
            try server.start()
            self.httpServer = server
        } catch {
            NSLog("AnkiNow: failed to start local HTTP server: \(error)")
        }
    }

    private func resolveWebRoot() -> URL {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("web", isDirectory: true),
           FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/web", isDirectory: true)
    }

    // MARK: - Menu Bar UI

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "rectangle.stack.fill", accessibilityDescription: "AnkiNow")
            button.imagePosition = .imageLeading
        }

        let menu = NSMenu()

        statsMenuItem = NSMenuItem(title: "Loading…", action: nil, keyEquivalent: "")
        statsMenuItem.isEnabled = false
        menu.addItem(statsMenuItem)

        menu.addItem(.separator())

        let reviewItem = NSMenuItem(title: "Review Now", action: #selector(reviewNowClicked), keyEquivalent: "r")
        reviewItem.target = self
        menu.addItem(reviewItem)

        let manageItem = NSMenuItem(title: "Manage Collection…", action: #selector(openWebUIClicked), keyEquivalent: "m")
        manageItem.target = self
        menu.addItem(manageItem)

        menu.addItem(.separator())

        let intervalSubmenu = NSMenu()
        for minutes in intervalOptions {
            let title = minutes == 0 ? "Paused" : "Every \(minutes) min"
            let item = NSMenuItem(title: title, action: #selector(selectInterval(_:)), keyEquivalent: "")
            item.target = self
            item.tag = minutes
            intervalSubmenu.addItem(item)
            intervalMenuItems[minutes] = item
        }
        let intervalParent = NSMenuItem(title: "Reminder Interval", action: nil, keyEquivalent: "")
        intervalParent.submenu = intervalSubmenu
        menu.addItem(intervalParent)

        let dbFolderItem = NSMenuItem(title: "Show Database in Finder", action: #selector(openDatabaseFolderClicked), keyEquivalent: "")
        dbFolderItem.target = self
        menu.addItem(dbFolderItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit AnkiNow", action: #selector(quitClicked), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateIntervalCheckmarks()
    }

    private func refreshMenuState() {
        let now = Int64(Date().timeIntervalSince1970)
        guard let stats = try? store.stats(now: now) else { return }

        statsMenuItem.title = "Due: \(stats.dueCards) · Total: \(stats.totalCards) · Today: \(stats.reviewedToday)"
        if let button = statusItem.button {
            button.title = stats.dueCards > 0 ? " \(stats.dueCards)" : ""
        }
    }

    private func updateIntervalCheckmarks() {
        let current = reminderIntervalMinutes
        for (minutes, item) in intervalMenuItems {
            item.state = (minutes == current) ? .on : .off
        }
    }

    private func rescheduleTimer() {
        schedulerTimer?.invalidate()
        schedulerTimer = nil

        let minutes = reminderIntervalMinutes
        guard minutes > 0 else { return }

        let seconds = TimeInterval(minutes * 60)
        schedulerTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.refreshMenuState()
                if !self.panelController.isVisible {
                    _ = self.panelController.showNextDueCard()
                }
            }
        }
    }

    // MARK: - Actions

    @objc private func reviewNowClicked() {
        if !panelController.showNextDueCard() {
            let alert = NSAlert()
            alert.messageText = "All Caught Up"
            alert.informativeText = "No flashcards are due right now. Open Manage Collection to add more cards or reset existing ones."
            alert.runModal()
        }
    }

    @objc private func openWebUIClicked() {
        guard let url = httpServer?.baseURL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func selectInterval(_ sender: NSMenuItem) {
        reminderIntervalMinutes = sender.tag
        updateIntervalCheckmarks()
        rescheduleTimer()
    }

    @objc private func openDatabaseFolderClicked() {
        NSWorkspace.shared.activateFileViewerSelecting([store.databaseURL])
    }

    @objc private func quitClicked() {
        NSApplication.shared.terminate(nil)
    }
}
