import AppKit
import SwiftUI

private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class FloatingPanelController {
    private let store: any ReviewStore
    private let onReviewFinished: () -> Void
    private let viewModel = FlashcardPillViewModel()
    private var panel: NonActivatingPanel?
    private var autoDismissTimer: Timer?
    private var remainingSeconds: Double = 0
    private var totalSeconds: Double = 12
    private var isShowing = false

    public init(store: any ReviewStore, onReviewFinished: @escaping () -> Void) {
        self.store = store
        self.onReviewFinished = onReviewFinished
        wireCallbacks()
    }

    public var isVisible: Bool { isShowing }

    @discardableResult
    public func showNextDueCard() -> Bool {
        let now = Int64(Date().timeIntervalSince1970)
        guard let card = try? store.nextDueCard(now: now) else {
            return false
        }
        present(card: card)
        return true
    }

    public func present(card: Card) {
        stopTimers()
        ensurePanel()
        positionPanelAtTopCenter()

        isShowing = true
        viewModel.dismissProgress = 1.0
        viewModel.phase = .collapsed
        panel?.orderFrontRegardless()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self = self, self.isShowing else { return }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.80)) {
                self.viewModel.phase = .front(card)
            }
            self.startAutoDismiss(duration: 12.0)
        }
    }

    public func hide() {
        stopTimers()
        guard isShowing else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            viewModel.phase = .collapsed
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
            guard let self = self else { return }
            self.panel?.orderOut(nil)
            self.isShowing = false
        }
    }

    // MARK: - Private

    private func wireCallbacks() {
        viewModel.onRate = { [weak self] card, rating in
            self?.handleRate(card: card, rating: rating)
        }
        viewModel.onUndo = { [weak self] snapshot in
            self?.handleUndo(snapshot: snapshot)
        }
        viewModel.onDismiss = { [weak self] in
            self?.hide()
        }
    }

    private func handleRate(card: Card, rating: Rating) {
        stopTimers()
        let now = Int64(Date().timeIntervalSince1970)
        guard let outcome = try? store.submitReview(cardId: card.id, rating: rating, now: now) else {
            hide()
            return
        }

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
        startAutoDismiss(duration: 3.2)
    }

    private func handleUndo(snapshot: ReviewSnapshot) {
        stopTimers()
        guard let restored = try? store.undoReview(snapshot: snapshot) else {
            hide()
            return
        }
        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
            viewModel.phase = .revealed(restored)
        }
        onReviewFinished()
    }

    private func ensurePanel() {
        if panel != nil { return }

        let hosting = NSHostingView(rootView: FlashcardPillView(viewModel: viewModel))
        hosting.frame = NSRect(x: 0, y: 0, width: 440, height: 152)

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
        p.ignoresMouseEvents = false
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
        let y = visible.maxY - size.height - 6.0
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func startAutoDismiss(duration: Double) {
        stopTimers()
        totalSeconds = duration
        remainingSeconds = duration
        viewModel.dismissProgress = 1.0

        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                // Pause countdown while the user hovers over the pill or is reading the revealed answer.
                if self.viewModel.isHovered {
                    return
                }
                if case .revealed = self.viewModel.phase {
                    return
                }
                self.remainingSeconds -= 0.05
                self.viewModel.dismissProgress = max(0, self.remainingSeconds / self.totalSeconds)
                if self.remainingSeconds <= 0 {
                    self.hide()
                }
            }
        }
    }

    private func stopTimers() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
    }
}
