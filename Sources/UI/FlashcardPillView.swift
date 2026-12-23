import SwiftUI

@MainActor
public final class FlashcardPillViewModel: ObservableObject {
    public enum Phase {
        case hidden
        case front(Card)
        case revealed(Card)
        case feedback(card: Card, rating: Rating, subtitle: String, snapshot: ReviewSnapshot)
    }

    @Published public var phase: Phase = .hidden
    @Published public var isHovered: Bool = false
    @Published public var isOptionHeld: Bool = false
    @Published public var dismissProgress: Double = 1.0
    @Published public var sessionIndex: Int = 1
    @Published public var sessionTotal: Int = 1

    public var onRate: ((Card, Rating) -> Void)?
    public var onUndo: ((ReviewSnapshot) -> Void)?
    public var onEdit: ((Card) -> Void)?
    public var onDismiss: (() -> Void)?
    public var onPillFrameChange: ((CGRect) -> Void)?

    public init() {}

    public func reveal() {
        if case .front(let card) = phase {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                phase = .revealed(card)
            }
        }
    }

    public func rate(_ rating: Rating) {
        if case .revealed(let card) = phase {
            onRate?(card, rating)
        }
    }

    public func triggerUndo() {
        if case .feedback(_, _, _, let snapshot) = phase {
            onUndo?(snapshot)
        }
    }

    public func edit(_ card: Card) {
        onEdit?(card)
    }

    public func dismiss() {
        onDismiss?()
    }
}

private struct PillFramePreferenceKey: PreferenceKey {
    static var defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty {
            value = next
        }
    }
}

public struct FlashcardPillView: View {
    @ObservedObject var viewModel: FlashcardPillViewModel

    public init(viewModel: FlashcardPillViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            content
        }
        .frame(width: 600, height: 224, alignment: .top)
        .coordinateSpace(name: "pillRoot")
        .onPreferenceChange(PillFramePreferenceKey.self) { rect in
            viewModel.onPillFrameChange?(rect)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .hidden:
            EmptyView()

        case .front(let card):
            pillContainer {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(card.front)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        topRightUtilityCluster(card: card, showDismissOnHover: true)
                            .padding(.top, 1)
                    }

                    Text("Click to reveal")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.58))

                    progressBar
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.reveal()
                }
            }

        case .revealed(let card):
            pillContainer {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        Text(card.front)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 12)
                        topRightUtilityCluster(card: card, showDismissOnHover: false)
                    }

                    HStack(alignment: .bottom, spacing: 20) {
                        VStack(alignment: .leading, spacing: 4) {
                            if !card.hint.isEmpty {
                                Text(card.hint)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.58))
                                    .lineLimit(1)
                            }

                            Text(card.back)
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)

                        HStack(spacing: 10) {
                            actionCircleButton(
                                systemName: "xmark",
                                background: Color(red: 0.95, green: 0.27, blue: 0.25),
                                help: "Again"
                            ) {
                                viewModel.rate(.again)
                            }

                            actionCircleButton(
                                systemName: "checkmark",
                                background: Color(red: 0.22, green: 0.78, blue: 0.35),
                                help: "Good"
                            ) {
                                viewModel.rate(.good)
                            }
                        }
                    }
                }
            }

        case .feedback(let card, let rating, let subtitle, _):
            pillContainer {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 12) {
                        Text(card.front)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 12)
                        topRightUtilityCluster(card: card, showDismissOnHover: false)
                    }

                    HStack(alignment: .center, spacing: 12) {
                        Text(subtitle)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.68))
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        Image(systemName: rating == .good ? "checkmark" : "arrow.triangle.2.circlepath")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(
                                rating == .good
                                    ? Color(red: 0.22, green: 0.78, blue: 0.35)
                                    : Color(red: 0.95, green: 0.27, blue: 0.25)
                            )

                        Button(action: { viewModel.triggerUndo() }) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .frame(width: 38, height: 38)
                                .background(Color.white.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Undo")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func topRightUtilityCluster(card: Card, showDismissOnHover: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            sessionBadge
            if viewModel.isOptionHeld {
                editCircleButton(card: card)
            }
            if showDismissOnHover && viewModel.isHovered {
                Button(action: { viewModel.dismiss() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.09), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .transition(.opacity.combined(with: .scale(scale: 0.88)))
            }
        }
        .frame(height: 22)
    }

    @ViewBuilder
    private var sessionBadge: some View {
        if viewModel.sessionTotal > 1 {
            Text("\(viewModel.sessionIndex)/\(viewModel.sessionTotal)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.65))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Color.white.opacity(0.08), in: Capsule())
        }
    }

    private func pillContainer<Content: View>(@ViewBuilder _ inner: () -> Content) -> some View {
        inner()
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .frame(width: 520, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color(red: 0.11, green: 0.13, blue: 0.17).opacity(0.96))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.32), radius: 14, x: 0, y: 8)
            )
            .background(
                GeometryReader { geo in
                    Color.clear
                        .preference(key: PillFramePreferenceKey.self, value: geo.frame(in: .named("pillRoot")))
                }
            )
            .padding(.top, 24)
            .animation(.easeOut(duration: 0.14), value: viewModel.isOptionHeld)
            .transition(
                .asymmetric(
                    insertion: .move(edge: .top).combined(with: .scale(scale: 0.96, anchor: .top)).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                )
            )
    }

    private func editCircleButton(card: Card) -> some View {
        Button(action: { viewModel.edit(card) }) {
            Image(systemName: "pencil")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(red: 0.62, green: 0.78, blue: 1.0))
                .frame(width: 22, height: 22)
                .background(Color(red: 0.31, green: 0.55, blue: 1.0).opacity(0.18), in: Circle())
                .overlay(
                    Circle()
                        .stroke(Color(red: 0.48, green: 0.68, blue: 1.0).opacity(0.32), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help("Edit Card")
        .transition(.opacity.combined(with: .scale(scale: 0.88)))
    }

    private func actionCircleButton(
        systemName: String,
        background: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(background, in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 3)
                Capsule()
                    .fill(Color(red: 0.42, green: 0.56, blue: 1.0))
                    .frame(width: max(0, geo.size.width * viewModel.dismissProgress), height: 3)
            }
        }
        .frame(height: 3)
        .padding(.top, 4)
    }
}
