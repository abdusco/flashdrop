import Foundation

public enum ReviewStoreError: Error, LocalizedError {
    case databaseError(String)
    case cardNotFound(Int64)
    case deckNotFound(Int64)
    case invalidInput(String)

    public var errorDescription: String? {
        switch self {
        case .databaseError(let msg): return "Database error: \(msg)"
        case .cardNotFound(let id): return "Card \(id) not found"
        case .deckNotFound(let id): return "Deck \(id) not found"
        case .invalidInput(let msg): return msg
        }
    }
}

/// Abstract storage/SRS boundary so the backend can later be swapped (e.g. Go c-archive or HTTP).
public protocol ReviewStore: Sendable {
    var databaseURL: URL { get }

    func listDecks(now: Int64) throws -> [Deck]
    func createDeck(name: String) throws -> Deck
    func renameDeck(id: Int64, name: String) throws -> Deck?
    func deleteDeck(id: Int64) throws -> Bool

    func listCards(
        deckId: Int64?,
        query: String?,
        status: CardStatusFilter,
        sort: CardSortOrder,
        now: Int64,
        limit: Int,
        offset: Int
    ) throws -> CardPage
    func getCard(id: Int64) throws -> Card?
    func createCard(front: String, hint: String, back: String, deckId: Int64?, deckName: String?) throws -> Card
    func updateCard(id: Int64, front: String, hint: String, back: String, deckId: Int64?, deckName: String?) throws -> Card?
    func deleteCard(id: Int64) throws -> Bool
    func importCards(_ items: [CardInput]) throws -> Int
    func resetCard(id: Int64, now: Int64) throws -> Card?

    func nextDueCard(now: Int64) throws -> Card?
    func nextUpcomingLearningDueAt(now: Int64, horizonSeconds: Int64) throws -> Int64?
    func submitReview(cardId: Int64, rating: Rating, now: Int64) throws -> ReviewOutcome
    func undoReview(snapshot: ReviewSnapshot) throws -> Card
    func stats(now: Int64) throws -> CollectionStats

    func loadSettings() throws -> AppSettings
    func saveSettings(_ settings: AppSettings) throws -> AppSettings
}
