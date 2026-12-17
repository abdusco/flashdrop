import Foundation

/// 2-button (Again / Good) spaced repetition scheduler modeled after SM-2 with learning steps.
public enum SRSEngine {
    public static let minuteSeconds: Int64 = 60
    public static let tenMinutesSeconds: Int64 = 10 * 60
    public static let daySeconds: Int64 = 24 * 60 * 60
    public static let minEaseFactor: Double = 1.3
    public static let maxEaseFactor: Double = 3.0

    public static func schedule(card: Card, rating: Rating, now: Int64) -> Card {
        var next = card
        next.updatedAt = now

        switch card.state {
        case .new, .learning, .relearning:
            switch rating {
            case .again:
                next.intervalSeconds = minuteSeconds
                next.repetitions = 0
                next.state = (card.state == .relearning) ? .relearning : .learning
                next.dueAt = now + next.intervalSeconds

            case .good:
                if card.intervalSeconds < tenMinutesSeconds && card.state != .relearning {
                    next.intervalSeconds = tenMinutesSeconds
                    next.state = .learning
                    next.dueAt = now + next.intervalSeconds
                } else {
                    next.state = .review
                    next.repetitions = max(1, card.repetitions + 1)
                    next.intervalSeconds = daySeconds
                    next.dueAt = now + next.intervalSeconds
                }
            }

        case .review:
            switch rating {
            case .again:
                next.lapses += 1
                next.repetitions = 0
                next.easeFactor = max(minEaseFactor, card.easeFactor - 0.20)
                next.intervalSeconds = minuteSeconds
                next.state = .relearning
                next.dueAt = now + next.intervalSeconds

            case .good:
                next.repetitions += 1
                next.easeFactor = min(maxEaseFactor, card.easeFactor + 0.05)
                if next.repetitions == 1 {
                    next.intervalSeconds = daySeconds
                } else if next.repetitions == 2 {
                    next.intervalSeconds = 6 * daySeconds
                } else {
                    let scaled = Double(max(daySeconds, card.intervalSeconds)) * next.easeFactor
                    next.intervalSeconds = max(daySeconds, Int64(scaled.rounded()))
                }
                next.state = .review
                next.dueAt = now + next.intervalSeconds
            }
        }

        return next
    }

    public static func formatInterval(_ seconds: Int64) -> String {
        if seconds < 60 {
            return "\(max(1, seconds))s"
        }
        if seconds < 3600 {
            return "\(seconds / 60)m"
        }
        if seconds < daySeconds {
            return "\(seconds / 3600)h"
        }
        let days = seconds / daySeconds
        if days < 30 {
            return "\(days)d"
        }
        let months = days / 30
        if months < 12 {
            return "\(months)mo"
        }
        let years = Double(days) / 365.0
        return String(format: "%.1fy", years)
    }
}
