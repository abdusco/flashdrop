import AppKit
import Foundation

@MainActor
public final class AppController: NSObject, NSApplicationDelegate {
    private var store: (any ReviewStore)!
    private var panelController: FloatingPanelController!
    private var settingsController: SettingsWindowController!
    private var hotkeyManager: HotkeyManager!
    private var httpServer: LocalHTTPServer?
    private var settings: AppSettings = .default

    private var statusItem: NSStatusItem!
    private var statsMenuItem: NSMenuItem!
    private var schedulerTimer: Timer?
    private var learningTimer: Timer?
    private var pendingLearningPopup: Bool = false

    public func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let dbURL = SQLiteReviewStore.defaultDatabaseURL()
            store = try SQLiteReviewStore(databaseURL: dbURL, seedIfEmpty: false)
            settings = (try? store.loadSettings()) ?? .default
        } catch {
            fatalError("Failed to initialize SQLite store: \(error)")
        }

        hotkeyManager = HotkeyManager()
        settingsController = SettingsWindowController(
            initialSettings: settings,
            databaseURL: store.databaseURL,
            onSave: { [weak self] updated in
                guard let self = self else { return }
                let saved = (try? self.store.saveSettings(updated)) ?? updated
                self.applySettings(saved)
            },
            onRecordingChanged: { [weak self] recording in
                self?.hotkeyManager.setSuspended(recording)
            },
            onRevealDatabase: { [weak self] in
                guard let self = self else { return }
                NSWorkspace.shared.activateFileViewerSelecting([self.store.databaseURL])
            }
        )
        panelController = FloatingPanelController(
            store: store,
            onReviewFinished: { [weak self] in
                self?.refreshMenuState()
                self?.scheduleLearningFollowUp()
            },
            onVisibilityChanged: { [weak self] visible in
                guard let self = self else { return }
                self.hotkeyManager.setPopupActive(visible)
                if !visible && self.pendingLearningPopup {
                    self.pendingLearningPopup = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self = self, !self.panelController.isVisible else { return }
                        self.refreshMenuState()
                        _ = self.panelController.startSession(count: self.settings.cardsPerSession)
                        self.scheduleLearningFollowUp()
                    }
                }
            },
            onEditCard: { [weak self] card in
                self?.openCardInEditor(cardId: card.id)
            }
        )

        hotkeyManager.onAction = { [weak self] action in
            self?.handleHotkeyAction(action)
        }
        hotkeyManager.apply(settings: settings)

        startLocalServer()
        setupStatusBar()
        refreshMenuState()
        rescheduleTimer()
        scheduleLearningFollowUp()

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, !self.panelController.isVisible else { return }
            _ = self.panelController.startSession(count: self.settings.cardsPerSession)
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        schedulerTimer?.invalidate()
        learningTimer?.invalidate()
        httpServer?.stop()
    }

    // MARK: - Settings & Hotkeys

    private func applySettings(_ updated: AppSettings) {
        settings = updated.normalized()
        settingsController.sync(settings: settings)
        hotkeyManager.apply(settings: settings)
        rescheduleTimer()
    }

    private func handleHotkeyAction(_ action: HotkeyAction) {
        switch action {
        case .trigger:
            if !panelController.isVisible {
                _ = panelController.startSession(count: settings.cardsPerSession)
            }
        case .reveal:
            panelController.handleRevealHotkey()
        case .again:
            panelController.handleAgainHotkey()
        case .good:
            panelController.handleGoodHotkey()
        case .undo:
            panelController.handleUndoHotkey()
        }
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
                    self?.panelController.refreshVisibleCard()
                    self?.scheduleLearningFollowUp()
                }
            },
            onSettingsChanged: { [weak self] updated in
                Task { @MainActor [weak self] in
                    self?.applySettings(updated)
                }
            },
            onTriggerPopup: { [weak self] in
                guard let self = self else { return false }
                var shown = false
                if Thread.isMainThread {
                    shown = MainActor.assumeIsolated {
                        self.panelController.startSession(count: self.settings.cardsPerSession)
                    }
                } else {
                    DispatchQueue.main.sync {
                        shown = MainActor.assumeIsolated {
                            self.panelController.startSession(count: self.settings.cardsPerSession)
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
            NSLog("FlashDrop: failed to start local HTTP server: \(error)")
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
            button.image = NSImage(systemSymbolName: "rectangle.stack.fill", accessibilityDescription: "FlashDrop")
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

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsClicked), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit FlashDrop", action: #selector(quitClicked), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func refreshMenuState() {
        let now = Int64(Date().timeIntervalSince1970)
        guard let stats = try? store.stats(now: now) else { return }

        statsMenuItem.title = "Due: \(stats.dueCards) · Total: \(stats.totalCards) · Today: \(stats.reviewedToday)"
        if let button = statusItem.button {
            button.title = stats.dueCards > 0 ? " \(stats.dueCards)" : ""
        }
    }

    private func rescheduleTimer() {
        schedulerTimer?.invalidate()
        schedulerTimer = nil

        let minutes = settings.reminderIntervalMinutes
        guard minutes > 0 else { return }

        let seconds = TimeInterval(minutes * 60)
        schedulerTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.refreshMenuState()
                if !self.panelController.isVisible {
                    _ = self.panelController.startSession(count: self.settings.cardsPerSession)
                }
            }
        }
    }

    /// Schedules a one-shot timer for the soonest upcoming learning/relearning card (e.g. 1m or 10m)
    /// so short-term SRS steps pop up on time even when the periodic interval is longer or paused.
    private func scheduleLearningFollowUp() {
        learningTimer?.invalidate()
        learningTimer = nil

        let now = Int64(Date().timeIntervalSince1970)
        guard let nextDue = try? store.nextUpcomingLearningDueAt(now: now, horizonSeconds: 15 * 60) else {
            return
        }

        let delay = TimeInterval(max(1, nextDue - now))
        learningTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.refreshMenuState()
                if self.panelController.isVisible {
                    self.pendingLearningPopup = true
                } else {
                    _ = self.panelController.startSession(count: self.settings.cardsPerSession)
                }
                self.scheduleLearningFollowUp()
            }
        }
    }

    // MARK: - Actions

    @objc private func reviewNowClicked() {
        if !panelController.startSession(count: settings.cardsPerSession) {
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

    private func openCardInEditor(cardId: Int64) {
        guard let baseURL = httpServer?.baseURL else { return }
        let url = baseURL
            .appendingPathComponent("cards")
            .appendingPathComponent(String(cardId))
            .appendingPathComponent("edit")
        NSWorkspace.shared.open(url)
    }

    @objc private func openSettingsClicked() {
        settingsController.show()
    }

    @objc private func quitClicked() {
        NSApplication.shared.terminate(nil)
    }
}
