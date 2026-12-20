import Foundation

public enum CardState: String, Codable, Sendable {
    case new
    case learning
    case review
    case relearning
}

public enum CardStatusFilter: String, Codable, Sendable {
    case all
    case due
    case new
    case learning
    case review
}

public enum CardSortOrder: String, Codable, Sendable {
    case due
    case newest
    case front
    case lapses
}

public struct CardPage: Codable, Sendable {
    public let items: [Card]
    public let total: Int
    public let limit: Int
    public let offset: Int

    public init(items: [Card], total: Int, limit: Int, offset: Int) {
        self.items = items
        self.total = total
        self.limit = limit
        self.offset = offset
    }
}

public enum Rating: Int, Codable, Sendable {
    case again = 1
    case good = 2
}

public struct Deck: Codable, Identifiable, Equatable, Sendable {
    public var id: Int64
    public var name: String
    public var cardCount: Int
    public var dueCount: Int
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: Int64,
        name: String,
        cardCount: Int = 0,
        dueCount: Int = 0,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.name = name
        self.cardCount = cardCount
        self.dueCount = dueCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct DeckInput: Codable, Sendable {
    public var name: String

    public init(name: String) {
        self.name = name
    }
}

public struct Card: Codable, Identifiable, Equatable, Sendable {
    public var id: Int64
    public var deckId: Int64
    public var deckName: String
    public var front: String
    public var hint: String
    public var back: String
    public var state: CardState
    public var easeFactor: Double
    public var intervalSeconds: Int64
    public var repetitions: Int
    public var lapses: Int
    public var dueAt: Int64
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: Int64,
        deckId: Int64,
        deckName: String,
        front: String,
        hint: String = "",
        back: String,
        state: CardState = .new,
        easeFactor: Double = 2.5,
        intervalSeconds: Int64 = 0,
        repetitions: Int = 0,
        lapses: Int = 0,
        dueAt: Int64,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.deckId = deckId
        self.deckName = deckName
        self.front = front
        self.hint = hint
        self.back = back
        self.state = state
        self.easeFactor = easeFactor
        self.intervalSeconds = intervalSeconds
        self.repetitions = repetitions
        self.lapses = lapses
        self.dueAt = dueAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct CardInput: Codable, Sendable {
    public var front: String
    public var hint: String?
    public var back: String
    public var deckId: Int64?
    public var deck: String?

    public init(front: String, hint: String? = nil, back: String, deckId: Int64? = nil, deck: String? = nil) {
        self.front = front
        self.hint = hint
        self.back = back
        self.deckId = deckId
        self.deck = deck
    }
}

public struct ReviewSnapshot: Sendable {
    public let previousCard: Card
    public let reviewLogId: Int64

    public init(previousCard: Card, reviewLogId: Int64) {
        self.previousCard = previousCard
        self.reviewLogId = reviewLogId
    }
}

public struct ReviewOutcome: Sendable {
    public let updatedCard: Card
    public let rating: Rating
    public let snapshot: ReviewSnapshot

    public init(updatedCard: Card, rating: Rating, snapshot: ReviewSnapshot) {
        self.updatedCard = updatedCard
        self.rating = rating
        self.snapshot = snapshot
    }
}

public struct CollectionStats: Codable, Sendable {
    public let totalCards: Int
    public let dueCards: Int
    public let newCards: Int
    public let learningCards: Int
    public let reviewCards: Int
    public let reviewedToday: Int
    public let decks: [Deck]

    public init(
        totalCards: Int,
        dueCards: Int,
        newCards: Int,
        learningCards: Int,
        reviewCards: Int,
        reviewedToday: Int,
        decks: [Deck]
    ) {
        self.totalCards = totalCards
        self.dueCards = dueCards
        self.newCards = newCards
        self.learningCards = learningCards
        self.reviewCards = reviewCards
        self.reviewedToday = reviewedToday
        self.decks = decks
    }
}

/// Bitmask flags for hotkey modifiers: 1 = Command, 2 = Shift, 4 = Option, 8 = Control.
public struct HotkeyBinding: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var display: String

    public init(keyCode: UInt32, modifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.display = display
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var reminderIntervalMinutes: Int
    public var cardsPerSession: Int
    public var triggerHotkey: HotkeyBinding?
    public var revealHotkey: HotkeyBinding?
    public var againHotkey: HotkeyBinding?
    public var goodHotkey: HotkeyBinding?
    public var undoHotkey: HotkeyBinding?

    public static let `default` = AppSettings(
        reminderIntervalMinutes: 15,
        cardsPerSession: 1,
        triggerHotkey: HotkeyBinding(keyCode: 15, modifiers: 5, display: "⌥⌘R"),   // Option+Cmd+R
        revealHotkey: HotkeyBinding(keyCode: 49, modifiers: 4, display: "⌥Space"), // Option+Space
        againHotkey: HotkeyBinding(keyCode: 18, modifiers: 4, display: "⌥1"),      // Option+1
        goodHotkey: HotkeyBinding(keyCode: 19, modifiers: 4, display: "⌥2"),       // Option+2
        undoHotkey: HotkeyBinding(keyCode: 6, modifiers: 4, display: "⌥Z")         // Option+Z
    )

    public init(
        reminderIntervalMinutes: Int,
        cardsPerSession: Int,
        triggerHotkey: HotkeyBinding?,
        revealHotkey: HotkeyBinding?,
        againHotkey: HotkeyBinding?,
        goodHotkey: HotkeyBinding?,
        undoHotkey: HotkeyBinding?
    ) {
        self.reminderIntervalMinutes = max(0, min(1440, reminderIntervalMinutes))
        self.cardsPerSession = max(1, min(10, cardsPerSession))
        self.triggerHotkey = triggerHotkey
        self.revealHotkey = revealHotkey
        self.againHotkey = againHotkey
        self.goodHotkey = goodHotkey
        self.undoHotkey = undoHotkey
    }

    public func normalized() -> AppSettings {
        AppSettings(
            reminderIntervalMinutes: max(0, min(1440, reminderIntervalMinutes)),
            cardsPerSession: max(1, min(10, cardsPerSession)),
            triggerHotkey: triggerHotkey,
            revealHotkey: revealHotkey,
            againHotkey: againHotkey,
            goodHotkey: goodHotkey,
            undoHotkey: undoHotkey
        )
    }
}

