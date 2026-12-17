import SwiftUI

@MainActor
public final class FlashcardPillViewModel: ObservableObject {
    public enum Phase {
        case collapsed
        case front(Card)
        case revealed(Card)
        case feedback(card: Card, rating: Rating, subtitle: String, snapshot: ReviewSnapshot)
    }

    @Published public var phase: Phase = .collapsed
    @Published public var isHovered: Bool = false
    @Published public var dismissProgress: Double = 1.0
    @Published public var sessionIndex: Int = 1
    @Published public var sessionTotal: Int = 1

    public var onRate: ((Card, Rating) -> Void)?
    public var onUndo: ((ReviewSnapshot) -> Void)?
    public var onDismiss: (() -> Void)?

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

    public func dismiss() {
        onDismiss?()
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
        .frame(width: 440, height: 158, alignment: .top)
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .collapsed:
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.25, green: 0.72, blue: 0.98), Color(red: 0.43, green: 0.36, blue: 0.96)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 96, height: 18)
                .shadow(color: Color(red: 0.32, green: 0.54, blue: 1.0).opacity(0.55), radius: 10, y: 3)
                .padding(.top, 8)
                .transition(.scale(scale: 0.5).combined(with: .opacity))

        case .front(let card):
            pillContainer {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(card.front)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        sessionBadge
                        if viewModel.isHovered {
                            Button(action: { viewModel.dismiss() }) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .frame(width: 24, height: 24)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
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
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(card.front)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if !card.hint.isEmpty {
                                Text(card.hint)
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundStyle(Color.white.opacity(0.62))
                                    .lineLimit(1)
                            }
                        }

                        Text(card.back)
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 6) {
                        sessionBadge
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
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(card.front)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if !card.hint.isEmpty {
                                Text(card.hint)
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundStyle(Color.white.opacity(0.58))
                                    .lineLimit(1)
                            }
                        }

                        Text(subtitle)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.68))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: rating == .good ? "checkmark" : "arrow.triangle.2.circlepath")
                        .font(.system(size: 16, weight: .bold))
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

    @ViewBuilder
    private var sessionBadge: some View {
        if viewModel.sessionTotal > 1 {
            Text("\(viewModel.sessionIndex)/\(viewModel.sessionTotal)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.10), in: Capsule())
        }
    }

    private func pillContainer<Content: View>(@ViewBuilder _ inner: () -> Content) -> some View {
        inner()
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(width: 416, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color(red: 0.11, green: 0.13, blue: 0.17).opacity(0.96))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 18, x: 0, y: 10)
            )
            .padding(.top, 8)
            .onHover { hovering in
                viewModel.isHovered = hovering
            }
            .transition(.scale(scale: 0.92, anchor: .top).combined(with: .opacity))
    }

    private func actionCircleButton(
        systemName: String,
        background: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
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
