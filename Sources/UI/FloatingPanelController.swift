import AppKit
import SwiftUI

private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class FloatingPanelController {
    private static let pillCornerRadius: CGFloat = 24

    private let store: any ReviewStore
    private let onReviewFinished: () -> Void
    private let onVisibilityChanged: (Bool) -> Void
    private let onEditCard: (Card) -> Void
    private let viewModel = FlashcardPillViewModel()
    private var panel: NonActivatingPanel?
    private var pillFrameInPanel: CGRect = .zero
    private var autoDismissTimer: Timer?
    private var modifierPollTimer: Timer?
    private var localFlagsMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var remainingSeconds: Double = 0
    private var totalSeconds: Double = 12
    private var isShowing = false
    private var sessionRemaining: Int = 1
    private var sessionTotal: Int = 1
    private var advanceOnTimerEnd: Bool = false

    public init(
        store: any ReviewStore,
        onReviewFinished: @escaping () -> Void,
        onVisibilityChanged: @escaping (Bool) -> Void = { _ in },
        onEditCard: @escaping (Card) -> Void = { _ in }
    ) {
        self.store = store
        self.onReviewFinished = onReviewFinished
        self.onVisibilityChanged = onVisibilityChanged
        self.onEditCard = onEditCard
        wireCallbacks()
    }

    public var isVisible: Bool { isShowing }

    @discardableResult
    public func startSession(count: Int) -> Bool {
        let clamped = max(1, min(10, count))
        let now = Int64(Date().timeIntervalSince1970)
        guard let card = try? store.nextDueCard(now: now) else {
            return false
        }
        sessionTotal = clamped
        sessionRemaining = clamped
        viewModel.sessionTotal = clamped
        viewModel.sessionIndex = 1
        present(card: card, animateFromCollapsed: !isShowing)
        return true
    }

    public func handleRevealHotkey() {
        viewModel.reveal()
    }

    public func handleAgainHotkey() {
        viewModel.rate(.again)
    }

    public func handleGoodHotkey() {
        viewModel.rate(.good)
    }

    public func handleUndoHotkey() {
        viewModel.triggerUndo()
    }

    /// Reloads the currently displayed card from storage so edits made in the web UI appear immediately.
    public func refreshVisibleCard() {
        guard isShowing else { return }
        switch viewModel.phase {
        case .hidden:
            break
        case .front(let card):
            if let fresh = try? store.getCard(id: card.id) {
                viewModel.phase = .front(fresh)
            } else {
                hide()
            }
        case .revealed(let card):
            if let fresh = try? store.getCard(id: card.id) {
                viewModel.phase = .revealed(fresh)
            } else {
                hide()
            }
        case .feedback(let card, let rating, let subtitle, let snapshot):
            if let fresh = try? store.getCard(id: card.id) {
                viewModel.phase = .feedback(card: fresh, rating: rating, subtitle: subtitle, snapshot: snapshot)
            } else {
                hide()
            }
        }
    }

    public func hide() {
        stopTimers()
        stopInputTracking()
        pillFrameInPanel = .zero
        panel?.ignoresMouseEvents = true
        updateHovered(false)
        guard isShowing else { return }
        withAnimation(.easeIn(duration: 0.20)) {
            viewModel.phase = .hidden
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            guard let self = self else { return }
            self.panel?.orderOut(nil)
            self.setShowing(false)
        }
    }

    // MARK: - Private

    private func present(card: Card, animateFromCollapsed: Bool) {
        stopTimers()
        advanceOnTimerEnd = false
        ensurePanel()
        positionPanelAtTopCenter()

        setShowing(true)
        startInputTracking()
        updateMousePassthrough()
        viewModel.dismissProgress = 1.0

        if animateFromCollapsed {
            viewModel.phase = .hidden
            panel?.orderFrontRegardless()

            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.isShowing else { return }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    self.viewModel.phase = .front(card)
                }
                self.startAutoDismiss(duration: 12.0, advanceWhenDone: false)
            }
        } else {
            panel?.orderFrontRegardless()
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                viewModel.phase = .front(card)
            }
            startAutoDismiss(duration: 12.0, advanceWhenDone: false)
        }
    }

    private func setShowing(_ showing: Bool) {
        guard isShowing != showing else { return }
        isShowing = showing
        onVisibilityChanged(showing)
    }

    private func wireCallbacks() {
        viewModel.onRate = { [weak self] card, rating in
            self?.handleRate(card: card, rating: rating)
        }
        viewModel.onUndo = { [weak self] snapshot in
            self?.handleUndo(snapshot: snapshot)
        }
        viewModel.onEdit = { [weak self] card in
            guard let self = self else { return }
            self.onEditCard(card)
            self.hide()
        }
        viewModel.onDismiss = { [weak self] in
            self?.hide()
        }
        viewModel.onPillFrameChange = { [weak self] rect in
            guard let self = self else { return }
            self.pillFrameInPanel = rect
            self.updateMousePassthrough()
        }
    }

    private func handleRate(card: Card, rating: Rating) {
        stopTimers()
        let now = Int64(Date().timeIntervalSince1970)
        guard let outcome = try? store.submitReview(cardId: card.id, rating: rating, now: now) else {
            hide()
            return
        }

        sessionRemaining = max(0, sessionRemaining - 1)
        let hasMoreInSession = sessionRemaining > 0

        let intervalText = SRSEngine.formatInterval(outcome.updatedCard.intervalSeconds)
        let subtitle = rating == .good
            ? "Nice · next review in \(intervalText)"
            : "No worries · seeing again in \(intervalText)"

        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
            viewModel.phase = .feedback(
                card: outcome.updatedCard,
                rating: rating,
                subtitle: subtitle,
                snapshot: outcome.snapshot
            )
        }
        onReviewFinished()
        startAutoDismiss(duration: hasMoreInSession ? 2.0 : 3.0, advanceWhenDone: hasMoreInSession)
    }

    private func handleUndo(snapshot: ReviewSnapshot) {
        stopTimers()
        advanceOnTimerEnd = false
        guard let restored = try? store.undoReview(snapshot: snapshot) else {
            hide()
            return
        }
        sessionRemaining = min(sessionTotal, sessionRemaining + 1)
        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
            viewModel.phase = .revealed(restored)
        }
        onReviewFinished()
    }

    private func advanceSessionOrHide() {
        let now = Int64(Date().timeIntervalSince1970)
        if sessionRemaining > 0, let nextCard = try? store.nextDueCard(now: now) {
            viewModel.sessionIndex = min(sessionTotal, (sessionTotal - sessionRemaining) + 1)
            present(card: nextCard, animateFromCollapsed: false)
        } else {
            hide()
        }
    }

    private func ensurePanel() {
        if panel != nil { return }

        let hosting = NSHostingView(rootView: FlashcardPillView(viewModel: viewModel))
        hosting.frame = NSRect(x: 0, y: 0, width: 600, height: 224)

        let p = NonActivatingPanel(
            contentRect: hosting.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.contentView = hosting
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        self.panel = p
    }

    private func positionPanelAtTopCenter() {
        guard let panel = panel else { return }
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let targetScreen = screen else { return }

        let visible = targetScreen.visibleFrame
        let size = panel.frame.size
        let x = visible.midX - (size.width / 2.0)
        // Offset upward by 16pt so the pill sits ~8pt below the menu bar while keeping 24pt top shadow room.
        let y = visible.maxY - size.height + 16.0
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func startAutoDismiss(duration: Double, advanceWhenDone: Bool) {
        stopTimers()
        totalSeconds = duration
        remainingSeconds = duration
        advanceOnTimerEnd = advanceWhenDone
        viewModel.dismissProgress = 1.0

        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if self.viewModel.isHovered || self.viewModel.isOptionHeld {
                    return
                }
                if case .revealed = self.viewModel.phase {
                    return
                }
                self.remainingSeconds -= 0.05
                self.viewModel.dismissProgress = max(0, self.remainingSeconds / self.totalSeconds)
                if self.remainingSeconds <= 0 {
                    if self.advanceOnTimerEnd {
                        self.advanceSessionOrHide()
                    } else {
                        self.hide()
                    }
                }
            }
        }
    }

    private func stopTimers() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
    }

    private func startInputTracking() {
        updateOptionHeld(NSEvent.modifierFlags.contains(.option))

        if localFlagsMonitor == nil {
            localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.updateOptionHeld(event.modifierFlags.contains(.option))
                return event
            }
        }
        if globalFlagsMonitor == nil {
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                let held = event.modifierFlags.contains(.option)
                Task { @MainActor [weak self] in
                    self?.updateOptionHeld(held)
                }
            }
        }

        let mouseMask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .leftMouseUp,
            .rightMouseUp,
            .otherMouseUp
        ]
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseMask) { [weak self] event in
                self?.updateMousePassthrough()
                return event
            }
        }
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseMask) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updateMousePassthrough()
                }
            }
        }

        if modifierPollTimer == nil {
            modifierPollTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self, self.isShowing else { return }
                    self.updateOptionHeld(NSEvent.modifierFlags.contains(.option))
                    self.updateMousePassthrough()
                }
            }
        }
    }

    private func stopInputTracking() {
        modifierPollTimer?.invalidate()
        modifierPollTimer = nil
        if let monitor = localFlagsMonitor {
            NSEvent.removeMonitor(monitor)
            localFlagsMonitor = nil
        }
        if let monitor = globalFlagsMonitor {
            NSEvent.removeMonitor(monitor)
            globalFlagsMonitor = nil
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        updateOptionHeld(false)
    }

    private func updateMousePassthrough() {
        guard isShowing, let panel = panel, !pillFrameInPanel.isEmpty else {
            panel?.ignoresMouseEvents = true
            updateHovered(false)
            return
        }

        let pillScreenRect = NSRect(
            x: panel.frame.minX + pillFrameInPanel.minX,
            y: panel.frame.maxY - pillFrameInPanel.maxY,
            width: pillFrameInPanel.width,
            height: pillFrameInPanel.height
        )
        let mouseLocation = NSEvent.mouseLocation
        let insidePill = Self.point(
            mouseLocation,
            isInsideRoundedRect: pillScreenRect,
            cornerRadius: Self.pillCornerRadius
        )

        // Avoid flipping passthrough mid-drag so dragging windows underneath or
        // dragging off a pill button to cancel behaves naturally.
        if NSEvent.pressedMouseButtons == 0 {
            if panel.ignoresMouseEvents == insidePill {
                panel.ignoresMouseEvents = !insidePill
            }
            updateHovered(insidePill)
        } else if !panel.ignoresMouseEvents {
            updateHovered(insidePill)
        }
    }

    private static func point(_ point: NSPoint, isInsideRoundedRect rect: NSRect, cornerRadius: CGFloat) -> Bool {
        guard rect.contains(point) else { return false }
        let r = min(cornerRadius, min(rect.width, rect.height) / 2.0)
        let innerMinX = rect.minX + r
        let innerMaxX = rect.maxX - r
        let innerMinY = rect.minY + r
        let innerMaxY = rect.maxY - r

        if point.x >= innerMinX && point.x <= innerMaxX { return true }
        if point.y >= innerMinY && point.y <= innerMaxY { return true }

        let cornerX = point.x < innerMinX ? innerMinX : innerMaxX
        let cornerY = point.y < innerMinY ? innerMinY : innerMaxY
        let dx = point.x - cornerX
        let dy = point.y - cornerY
        return (dx * dx + dy * dy) <= (r * r)
    }

    private func updateHovered(_ hovered: Bool) {
        guard viewModel.isHovered != hovered else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            viewModel.isHovered = hovered
        }
    }

    private func updateOptionHeld(_ held: Bool) {
        guard viewModel.isOptionHeld != held else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            viewModel.isOptionHeld = held
        }
    }
}
