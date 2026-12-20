import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class SQLiteReviewStore: ReviewStore, @unchecked Sendable {
    public let databaseURL: URL
    private let queue = DispatchQueue(label: "dev.abdus.apps.flashdrop.sqlite", qos: .userInitiated)
    private var db: OpaquePointer?

    public init(databaseURL: URL, seedIfEmpty: Bool = true) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open database"
            sqlite3_close(handle)
            throw ReviewStoreError.databaseError(msg)
        }
        self.db = handle

        try queue.sync {
            try execLocked("PRAGMA journal_mode = WAL;")
            try execLocked("PRAGMA busy_timeout = 5000;")
            try execLocked("PRAGMA foreign_keys = ON;")
            try migrateLocked()
            if seedIfEmpty {
                try seedStarterCardsIfEmptyLocked()
            }
        }
    }

    deinit {
        if let db = db {
            sqlite3_close(db)
        }
    }

    public static func defaultDatabaseURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("FlashDrop", isDirectory: true).appendingPathComponent("flashdrop.db")
    }

    // MARK: - Decks

    public func listDecks(now: Int64) throws -> [Deck] {
        try queue.sync {
            try listDecksLocked(now: now)
        }
    }

    public func createDeck(name: String) throws -> Deck {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            throw ReviewStoreError.invalidInput("Deck name is required.")
        }
        let now = Int64(Date().timeIntervalSince1970)
        return try queue.sync {
            let sql = "INSERT INTO decks (name, created_at, updated_at) VALUES (?, ?, ?);"
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, cleanName)
            sqlite3_bind_int64(stmt, 2, now)
            sqlite3_bind_int64(stmt, 3, now)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                let err = lastErrorLocked()
                if case .databaseError(let msg) = err, msg.lowercased().contains("unique") {
                    throw ReviewStoreError.invalidInput("A deck named \"\(cleanName)\" already exists.")
                }
                throw err
            }
            let id = sqlite3_last_insert_rowid(db)
            return Deck(id: id, name: cleanName, cardCount: 0, dueCount: 0, createdAt: now, updatedAt: now)
        }
    }

    public func renameDeck(id: Int64, name: String) throws -> Deck? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            throw ReviewStoreError.invalidInput("Deck name is required.")
        }
        let now = Int64(Date().timeIntervalSince1970)
        return try queue.sync {
            let sql = "UPDATE decks SET name = ?, updated_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, cleanName)
            sqlite3_bind_int64(stmt, 2, now)
            sqlite3_bind_int64(stmt, 3, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                let err = lastErrorLocked()
                if case .databaseError(let msg) = err, msg.lowercased().contains("unique") {
                    throw ReviewStoreError.invalidInput("A deck named \"\(cleanName)\" already exists.")
                }
                throw err
            }
            if sqlite3_changes(db) == 0 {
                return nil
            }
            return try getDeckLocked(id: id, now: now)
        }
    }

    public func deleteDeck(id: Int64) throws -> Bool {
        try queue.sync {
            let sql = "DELETE FROM decks WHERE id = ?;"
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastErrorLocked()
            }
            return sqlite3_changes(db) > 0
        }
    }

    // MARK: - Cards

    public func listCards(
        deckId: Int64? = nil,
        query: String? = nil,
        status: CardStatusFilter = .all,
        sort: CardSortOrder = .due,
        now: Int64 = Int64(Date().timeIntervalSince1970),
        limit: Int = 50,
        offset: Int = 0
    ) throws -> CardPage {
        let clampedLimit = max(1, min(500, limit))
        let clampedOffset = max(0, offset)

        return try queue.sync {
            var clauses: [String] = []
            var textBindings: [(Int32, String)] = []
            var intBindings: [(Int32, Int64)] = []
            var bindIndex: Int32 = 1

            if let deckId = deckId {
                clauses.append("c.deck_id = ?")
                intBindings.append((bindIndex, deckId))
                bindIndex += 1
            }
            if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
                clauses.append("(c.front LIKE ? OR c.hint LIKE ? OR c.back LIKE ? OR d.name LIKE ?)")
                let pattern = "%\(q)%"
                for _ in 0..<4 {
                    textBindings.append((bindIndex, pattern))
                    bindIndex += 1
                }
            }
            switch status {
            case .all:
                break
            case .due:
                clauses.append("c.due_at <= ?")
                intBindings.append((bindIndex, now))
                bindIndex += 1
            case .new:
                clauses.append("c.state = 'new'")
            case .learning:
                clauses.append("c.state IN ('learning', 'relearning')")
            case .review:
                clauses.append("c.state = 'review'")
            }

            let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")

            let countSQL = """
            SELECT COUNT(*)
            FROM cards c
            JOIN decks d ON d.id = c.deck_id
            \(whereSQL);
            """
            var countStmt: OpaquePointer?
            try prepareLocked(countSQL, &countStmt)
            defer { sqlite3_finalize(countStmt) }

            for (idx, val) in intBindings {
                sqlite3_bind_int64(countStmt, idx, val)
            }
            for (idx, val) in textBindings {
                bindText(countStmt, idx, val)
            }

            let total: Int
            if sqlite3_step(countStmt) == SQLITE_ROW {
                total = Int(sqlite3_column_int64(countStmt, 0))
            } else {
                total = 0
            }

            let orderSQL: String
            switch sort {
            case .due:
                orderSQL = "c.due_at ASC, c.id DESC"
            case .newest:
                orderSQL = "c.created_at DESC, c.id DESC"
            case .front:
                orderSQL = "c.front COLLATE NOCASE ASC, c.id ASC"
            case .lapses:
                orderSQL = "c.lapses DESC, c.due_at ASC, c.id DESC"
            }

            let sql = """
            SELECT c.id, c.deck_id, d.name, c.front, c.hint, c.back, c.state,
                   c.ease_factor, c.interval_seconds, c.repetitions, c.lapses,
                   c.due_at, c.created_at, c.updated_at
            FROM cards c
            JOIN decks d ON d.id = c.deck_id
            \(whereSQL)
            ORDER BY \(orderSQL)
            LIMIT ? OFFSET ?;
            """

            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }

            for (idx, val) in intBindings {
                sqlite3_bind_int64(stmt, idx, val)
            }
            for (idx, val) in textBindings {
                bindText(stmt, idx, val)
            }
            sqlite3_bind_int64(stmt, bindIndex, Int64(clampedLimit))
            sqlite3_bind_int64(stmt, bindIndex + 1, Int64(clampedOffset))

            var result: [Card] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                result.append(readCard(stmt))
            }
            return CardPage(items: result, total: total, limit: clampedLimit, offset: clampedOffset)
        }
    }

    public func getCard(id: Int64) throws -> Card? {
        try queue.sync {
            try getCardLocked(id: id)
        }
    }

    public func createCard(front: String, hint: String, back: String, deckId: Int64?, deckName: String?) throws -> Card {
        let cleanFront = front.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBack = back.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHint = hint.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanFront.isEmpty, !cleanBack.isEmpty else {
            throw ReviewStoreError.invalidInput("Front and back are required.")
        }

        let now = Int64(Date().timeIntervalSince1970)
        return try queue.sync {
            let resolved = try resolveDeckLocked(deckId: deckId, deckName: deckName, now: now)
            return try insertCardLocked(
                deckId: resolved.id,
                deckName: resolved.name,
                front: cleanFront,
                hint: cleanHint,
                back: cleanBack,
                now: now
            )
        }
    }

    public func updateCard(id: Int64, front: String, hint: String, back: String, deckId: Int64?, deckName: String?) throws -> Card? {
        let cleanFront = front.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBack = back.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHint = hint.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanFront.isEmpty, !cleanBack.isEmpty else {
            throw ReviewStoreError.invalidInput("Front and back are required.")
        }

        let now = Int64(Date().timeIntervalSince1970)
        return try queue.sync {
            let resolved = try resolveDeckLocked(deckId: deckId, deckName: deckName, now: now)
            let sql = """
            UPDATE cards
            SET deck_id = ?, front = ?, hint = ?, back = ?, updated_at = ?
            WHERE id = ?;
            """
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, resolved.id)
            bindText(stmt, 2, cleanFront)
            bindText(stmt, 3, cleanHint)
            bindText(stmt, 4, cleanBack)
            sqlite3_bind_int64(stmt, 5, now)
            sqlite3_bind_int64(stmt, 6, id)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastErrorLocked()
            }
            if sqlite3_changes(db) == 0 {
                return nil
            }
            return try getCardLocked(id: id)
        }
    }

    public func deleteCard(id: Int64) throws -> Bool {
        try queue.sync {
            let sql = "DELETE FROM cards WHERE id = ?;"
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastErrorLocked()
            }
            return sqlite3_changes(db) > 0
        }
    }

    public func importCards(_ items: [CardInput]) throws -> Int {
        let now = Int64(Date().timeIntervalSince1970)
        return try queue.sync {
            try execLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                var count = 0
                for item in items {
                    let front = item.front.trimmingCharacters(in: .whitespacesAndNewlines)
                    let back = item.back.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !front.isEmpty, !back.isEmpty else { continue }
                    let hint = (item.hint ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolved = try resolveDeckLocked(deckId: item.deckId, deckName: item.deck, now: now)
                    _ = try insertCardLocked(
                        deckId: resolved.id,
                        deckName: resolved.name,
                        front: front,
                        hint: hint,
                        back: back,
                        now: now
                    )
                    count += 1
                }
                try execLocked("COMMIT;")
                return count
            } catch {
                try? execLocked("ROLLBACK;")
                throw error
            }
        }
    }

    public func resetCard(id: Int64, now: Int64) throws -> Card? {
        try queue.sync {
            let sql = """
            UPDATE cards
            SET state = 'new', ease_factor = 2.5, interval_seconds = 0,
                repetitions = 0, lapses = 0, due_at = ?, updated_at = ?
            WHERE id = ?;
            """
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, now)
            sqlite3_bind_int64(stmt, 2, now)
            sqlite3_bind_int64(stmt, 3, id)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastErrorLocked()
            }
            if sqlite3_changes(db) == 0 {
                return nil
            }
            return try getCardLocked(id: id)
        }
    }

    // MARK: - Review & Stats

    public func nextDueCard(now: Int64) throws -> Card? {
        try queue.sync {
            let sql = """
            SELECT c.id, c.deck_id, d.name, c.front, c.hint, c.back, c.state,
                   c.ease_factor, c.interval_seconds, c.repetitions, c.lapses,
                   c.due_at, c.created_at, c.updated_at
            FROM cards c
            JOIN decks d ON d.id = c.deck_id
            WHERE c.due_at <= ?
            ORDER BY
                CASE c.state
                    WHEN 'relearning' THEN 0
                    WHEN 'learning' THEN 1
                    WHEN 'review' THEN 2
                    ELSE 3
                END ASC,
                c.due_at ASC,
                c.id ASC
            LIMIT 1;
            """
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, now)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return readCard(stmt)
            }
            return nil
        }
    }

    public func nextUpcomingLearningDueAt(now: Int64, horizonSeconds: Int64) throws -> Int64? {
        try queue.sync {
            let sql = """
            SELECT MIN(due_at)
            FROM cards
            WHERE state IN ('learning', 'relearning')
              AND due_at > ?
              AND due_at <= ?;
            """
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, now)
            sqlite3_bind_int64(stmt, 2, now + horizonSeconds)
            if sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                return sqlite3_column_int64(stmt, 0)
            }
            return nil
        }
    }

    public func submitReview(cardId: Int64, rating: Rating, now: Int64) throws -> ReviewOutcome {
        try queue.sync {
            guard let previous = try getCardLocked(id: cardId) else {
                throw ReviewStoreError.cardNotFound(cardId)
            }

            let updated = SRSEngine.schedule(card: previous, rating: rating, now: now)

            try execLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try saveCardStateLocked(updated)
                let logId = try insertReviewLogLocked(
                    cardId: cardId,
                    rating: rating,
                    previousInterval: previous.intervalSeconds,
                    newInterval: updated.intervalSeconds,
                    reviewedAt: now
                )
                try execLocked("COMMIT;")
                let snapshot = ReviewSnapshot(previousCard: previous, reviewLogId: logId)
                return ReviewOutcome(updatedCard: updated, rating: rating, snapshot: snapshot)
            } catch {
                try? execLocked("ROLLBACK;")
                throw error
            }
        }
    }

    public func undoReview(snapshot: ReviewSnapshot) throws -> Card {
        try queue.sync {
            try execLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try saveCardStateLocked(snapshot.previousCard)
                let delSQL = "DELETE FROM review_logs WHERE id = ?;"
                var stmt: OpaquePointer?
                try prepareLocked(delSQL, &stmt)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, snapshot.reviewLogId)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw lastErrorLocked()
                }
                try execLocked("COMMIT;")
                return try getCardLocked(id: snapshot.previousCard.id) ?? snapshot.previousCard
            } catch {
                try? execLocked("ROLLBACK;")
                throw error
            }
        }
    }

    public func stats(now: Int64) throws -> CollectionStats {
        let startOfDay = Int64(Calendar.current.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(now))).timeIntervalSince1970)
        return try queue.sync {
            let total = try scalarIntLocked("SELECT COUNT(*) FROM cards;")
            let due = try scalarIntLocked("SELECT COUNT(*) FROM cards WHERE due_at <= ?;", bindInt64: now)
            let newCount = try scalarIntLocked("SELECT COUNT(*) FROM cards WHERE state = 'new';")
            let learningCount = try scalarIntLocked("SELECT COUNT(*) FROM cards WHERE state IN ('learning', 'relearning');")
            let reviewCount = try scalarIntLocked("SELECT COUNT(*) FROM cards WHERE state = 'review';")
            let reviewedToday = try scalarIntLocked("SELECT COUNT(*) FROM review_logs WHERE reviewed_at >= ?;", bindInt64: startOfDay)
            let decks = try listDecksLocked(now: now)

            return CollectionStats(
                totalCards: total,
                dueCards: due,
                newCards: newCount,
                learningCards: learningCount,
                reviewCards: reviewCount,
                reviewedToday: reviewedToday,
                decks: decks
            )
        }
    }

    // MARK: - Settings

    public func loadSettings() throws -> AppSettings {
        try queue.sync {
            let sql = "SELECT value FROM settings WHERE key = 'app_settings';"
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                let raw = columnText(stmt, 0)
                if let data = raw.data(using: .utf8),
                   let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
                    return decoded.normalized()
                }
            }
            return .default
        }
    }

    public func saveSettings(_ settings: AppSettings) throws -> AppSettings {
        let clean = settings.normalized()
        let encoded = try JSONEncoder().encode(clean)
        guard let jsonString = String(data: encoded, encoding: .utf8) else {
            throw ReviewStoreError.invalidInput("Unable to encode settings")
        }
        try queue.sync {
            let sql = """
            INSERT INTO settings (key, value) VALUES ('app_settings', ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, jsonString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastErrorLocked()
            }
        }
        return clean
    }

    // MARK: - Migrations & Internals

    private func migrateLocked() throws {
        try execLocked("""
        CREATE TABLE IF NOT EXISTS decks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL UNIQUE COLLATE NOCASE,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        """)

        // If an older DB exists with a `deck` TEXT column on `cards`, migrate it to `decks` + `deck_id`.
        if try tableExistsLocked("cards") && !columnExistsLocked(table: "cards", column: "deck_id") {
            try migrateLegacyDeckColumnLocked()
        }

        try execLocked("""
        CREATE TABLE IF NOT EXISTS cards (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            deck_id INTEGER NOT NULL,
            front TEXT NOT NULL,
            hint TEXT NOT NULL DEFAULT '',
            back TEXT NOT NULL,
            state TEXT NOT NULL DEFAULT 'new',
            ease_factor REAL NOT NULL DEFAULT 2.5,
            interval_seconds INTEGER NOT NULL DEFAULT 0,
            repetitions INTEGER NOT NULL DEFAULT 0,
            lapses INTEGER NOT NULL DEFAULT 0,
            due_at INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            FOREIGN KEY(deck_id) REFERENCES decks(id) ON DELETE CASCADE
        );
        """)
        try execLocked("CREATE INDEX IF NOT EXISTS idx_cards_due_at ON cards(due_at);")
        try execLocked("CREATE INDEX IF NOT EXISTS idx_cards_deck_id ON cards(deck_id);")

        try execLocked("""
        CREATE TABLE IF NOT EXISTS review_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            card_id INTEGER NOT NULL,
            rating INTEGER NOT NULL,
            previous_interval INTEGER NOT NULL,
            new_interval INTEGER NOT NULL,
            reviewed_at INTEGER NOT NULL,
            FOREIGN KEY(card_id) REFERENCES cards(id) ON DELETE CASCADE
        );
        """)
        try execLocked("CREATE INDEX IF NOT EXISTS idx_review_logs_reviewed_at ON review_logs(reviewed_at);")

        try execLocked("""
        CREATE TABLE IF NOT EXISTS settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """)
    }

    private func migrateLegacyDeckColumnLocked() throws {
        let now = Int64(Date().timeIntervalSince1970)
        try execLocked("PRAGMA foreign_keys = OFF;")
        defer { try? execLocked("PRAGMA foreign_keys = ON;") }

        try execLocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try execLocked("""
            INSERT OR IGNORE INTO decks (name, created_at, updated_at)
            SELECT DISTINCT CASE WHEN TRIM(deck) = '' THEN 'Default' ELSE TRIM(deck) END, \(now), \(now)
            FROM cards;
            """)
            try execLocked("""
            CREATE TABLE cards_new (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                deck_id INTEGER NOT NULL,
                front TEXT NOT NULL,
                hint TEXT NOT NULL DEFAULT '',
                back TEXT NOT NULL,
                state TEXT NOT NULL DEFAULT 'new',
                ease_factor REAL NOT NULL DEFAULT 2.5,
                interval_seconds INTEGER NOT NULL DEFAULT 0,
                repetitions INTEGER NOT NULL DEFAULT 0,
                lapses INTEGER NOT NULL DEFAULT 0,
                due_at INTEGER NOT NULL,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL,
                FOREIGN KEY(deck_id) REFERENCES decks(id) ON DELETE CASCADE
            );
            """)
            try execLocked("""
            INSERT INTO cards_new (
                id, deck_id, front, hint, back, state, ease_factor,
                interval_seconds, repetitions, lapses, due_at, created_at, updated_at
            )
            SELECT c.id, d.id, c.front, c.hint, c.back, c.state, c.ease_factor,
                   c.interval_seconds, c.repetitions, c.lapses, c.due_at, c.created_at, c.updated_at
            FROM cards c
            JOIN decks d ON d.name = CASE WHEN TRIM(c.deck) = '' THEN 'Default' ELSE TRIM(c.deck) END;
            """)
            try execLocked("DROP TABLE cards;")
            try execLocked("ALTER TABLE cards_new RENAME TO cards;")
            try execLocked("COMMIT;")
        } catch {
            try? execLocked("ROLLBACK;")
            throw error
        }
    }

    private func tableExistsLocked(_ name: String) throws -> Bool {
        let sql = "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?;"
        var stmt: OpaquePointer?
        try prepareLocked(sql, &stmt)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, name)
        return sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0) > 0
    }

    private func columnExistsLocked(table: String, column: String) throws -> Bool {
        var stmt: OpaquePointer?
        try prepareLocked("PRAGMA table_info(\(table));", &stmt)
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if columnText(stmt, 1) == column {
                return true
            }
        }
        return false
    }

    private func seedStarterCardsIfEmptyLocked() throws {
        let deckCount = try scalarIntLocked("SELECT COUNT(*) FROM decks;")
        let cardCount = try scalarIntLocked("SELECT COUNT(*) FROM cards;")
        guard deckCount == 0 && cardCount == 0 else { return }

        let now = Int64(Date().timeIntervalSince1970)
        let starters: [(String, String, String, String)] = [
            ("🇨🇳 马上", "mǎshàng", "at once; immediately; right away", "Chinese"),
            ("🇨🇳 习惯", "xíguàn", "habit; to be used to", "Chinese"),
            ("🇯🇵 懐かしい", "なつかしい (natsukashii)", "nostalgic; fondly remembered", "Japanese"),
            ("Spaced Repetition", "SRS", "Reviewing material at increasing intervals right before you forget it", "General")
        ]
        for (front, hint, back, deckName) in starters {
            let deck = try findOrCreateDeckLocked(name: deckName, now: now)
            _ = try insertCardLocked(
                deckId: deck.id,
                deckName: deck.name,
                front: front,
                hint: hint,
                back: back,
                now: now
            )
        }
    }

    private func listDecksLocked(now: Int64) throws -> [Deck] {
        let sql = """
        SELECT d.id, d.name,
               COUNT(c.id) AS card_count,
               SUM(CASE WHEN c.due_at <= ? THEN 1 ELSE 0 END) AS due_count,
               d.created_at, d.updated_at
        FROM decks d
        LEFT JOIN cards c ON c.deck_id = d.id
        GROUP BY d.id
        ORDER BY d.name COLLATE NOCASE ASC;
        """
        var stmt: OpaquePointer?
        try prepareLocked(sql, &stmt)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, now)

        var decks: [Deck] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            decks.append(readDeck(stmt))
        }
        return decks
    }

    private func getDeckLocked(id: Int64, now: Int64) throws -> Deck? {
        let sql = """
        SELECT d.id, d.name,
               COUNT(c.id) AS card_count,
               SUM(CASE WHEN c.due_at <= ? THEN 1 ELSE 0 END) AS due_count,
               d.created_at, d.updated_at
        FROM decks d
        LEFT JOIN cards c ON c.deck_id = d.id
        WHERE d.id = ?
        GROUP BY d.id;
        """
        var stmt: OpaquePointer?
        try prepareLocked(sql, &stmt)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, now)
        sqlite3_bind_int64(stmt, 2, id)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return readDeck(stmt)
        }
        return nil
    }

    private func resolveDeckLocked(deckId: Int64?, deckName: String?, now: Int64) throws -> (id: Int64, name: String) {
        if let deckId = deckId {
            let sql = "SELECT id, name FROM decks WHERE id = ?;"
            var stmt: OpaquePointer?
            try prepareLocked(sql, &stmt)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, deckId)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return (sqlite3_column_int64(stmt, 0), columnText(stmt, 1))
            }
            throw ReviewStoreError.deckNotFound(deckId)
        }

        let cleanName = (deckName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetName = cleanName.isEmpty ? "Default" : cleanName
        return try findOrCreateDeckLocked(name: targetName, now: now)
    }

    private func findOrCreateDeckLocked(name: String, now: Int64) throws -> (id: Int64, name: String) {
        let selectSQL = "SELECT id, name FROM decks WHERE name = ? COLLATE NOCASE;"
        var selectStmt: OpaquePointer?
        try prepareLocked(selectSQL, &selectStmt)
        defer { sqlite3_finalize(selectStmt) }
        bindText(selectStmt, 1, name)
        if sqlite3_step(selectStmt) == SQLITE_ROW {
            return (sqlite3_column_int64(selectStmt, 0), columnText(selectStmt, 1))
        }

        let insertSQL = "INSERT INTO decks (name, created_at, updated_at) VALUES (?, ?, ?);"
        var insertStmt: OpaquePointer?
        try prepareLocked(insertSQL, &insertStmt)
        defer { sqlite3_finalize(insertStmt) }
        bindText(insertStmt, 1, name)
        sqlite3_bind_int64(insertStmt, 2, now)
        sqlite3_bind_int64(insertStmt, 3, now)
        guard sqlite3_step(insertStmt) == SQLITE_DONE else {
            throw lastErrorLocked()
        }
        return (sqlite3_last_insert_rowid(db), name)
    }

    private func insertCardLocked(
        deckId: Int64,
        deckName: String,
        front: String,
        hint: String,
        back: String,
        now: Int64
    ) throws -> Card {
        let sql = """
        INSERT INTO cards (deck_id, front, hint, back, state, ease_factor, interval_seconds, repetitions, lapses, due_at, created_at, updated_at)
        VALUES (?, ?, ?, ?, 'new', 2.5, 0, 0, 0, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        try prepareLocked(sql, &stmt)
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, deckId)
        bindText(stmt, 2, front)
        bindText(stmt, 3, hint)
        bindText(stmt, 4, back)
        sqlite3_bind_int64(stmt, 5, now)
        sqlite3_bind_int64(stmt, 6, now)
        sqlite3_bind_int64(stmt, 7, now)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastErrorLocked()
        }
        let id = sqlite3_last_insert_rowid(db)
        return Card(
            id: id,
            deckId: deckId,
            deckName: deckName,
            front: front,
            hint: hint,
            back: back,
            state: .new,
            easeFactor: 2.5,
            intervalSeconds: 0,
            repetitions: 0,
            lapses: 0,
            dueAt: now,
            createdAt: now,
            updatedAt: now
        )
    }

    private func getCardLocked(id: Int64) throws -> Card? {
        let sql = """
        SELECT c.id, c.deck_id, d.name, c.front, c.hint, c.back, c.state,
               c.ease_factor, c.interval_seconds, c.repetitions, c.lapses,
               c.due_at, c.created_at, c.updated_at
        FROM cards c
        JOIN decks d ON d.id = c.deck_id
        WHERE c.id = ?;
        """
        var stmt: OpaquePointer?
        try prepareLocked(sql, &stmt)
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, id)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return readCard(stmt)
        }
        return nil
    }

    private func saveCardStateLocked(_ card: Card) throws {
        let sql = """
        UPDATE cards
        SET state = ?, ease_factor = ?, interval_seconds = ?, repetitions = ?,
            lapses = ?, due_at = ?, updated_at = ?
        WHERE id = ?;
        """
        var stmt: OpaquePointer?
        try prepareLocked(sql, &stmt)
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, 1, card.state.rawValue)
        sqlite3_bind_double(stmt, 2, card.easeFactor)
        sqlite3_bind_int64(stmt, 3, card.intervalSeconds)
        sqlite3_bind_int(stmt, 4, Int32(card.repetitions))
        sqlite3_bind_int(stmt, 5, Int32(card.lapses))
        sqlite3_bind_int64(stmt, 6, card.dueAt)
        sqlite3_bind_int64(stmt, 7, card.updatedAt)
        sqlite3_bind_int64(stmt, 8, card.id)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastErrorLocked()
        }
    }

    private func insertReviewLogLocked(
        cardId: Int64,
        rating: Rating,
        previousInterval: Int64,
        newInterval: Int64,
        reviewedAt: Int64
    ) throws -> Int64 {
        let sql = """
        INSERT INTO review_logs (card_id, rating, previous_interval, new_interval, reviewed_at)
        VALUES (?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        try prepareLocked(sql, &stmt)
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, cardId)
        sqlite3_bind_int(stmt, 2, Int32(rating.rawValue))
        sqlite3_bind_int64(stmt, 3, previousInterval)
        sqlite3_bind_int64(stmt, 4, newInterval)
        sqlite3_bind_int64(stmt, 5, reviewedAt)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastErrorLocked()
        }
        return sqlite3_last_insert_rowid(db)
    }

    private func readDeck(_ stmt: OpaquePointer?) -> Deck {
        Deck(
            id: sqlite3_column_int64(stmt, 0),
            name: columnText(stmt, 1),
            cardCount: Int(sqlite3_column_int64(stmt, 2)),
            dueCount: Int(sqlite3_column_int64(stmt, 3)),
            createdAt: sqlite3_column_int64(stmt, 4),
            updatedAt: sqlite3_column_int64(stmt, 5)
        )
    }

    private func readCard(_ stmt: OpaquePointer?) -> Card {
        Card(
            id: sqlite3_column_int64(stmt, 0),
            deckId: sqlite3_column_int64(stmt, 1),
            deckName: columnText(stmt, 2),
            front: columnText(stmt, 3),
            hint: columnText(stmt, 4),
            back: columnText(stmt, 5),
            state: CardState(rawValue: columnText(stmt, 6)) ?? .new,
            easeFactor: sqlite3_column_double(stmt, 7),
            intervalSeconds: sqlite3_column_int64(stmt, 8),
            repetitions: Int(sqlite3_column_int(stmt, 9)),
            lapses: Int(sqlite3_column_int(stmt, 10)),
            dueAt: sqlite3_column_int64(stmt, 11),
            createdAt: sqlite3_column_int64(stmt, 12),
            updatedAt: sqlite3_column_int64(stmt, 13)
        )
    }

    private func scalarIntLocked(_ sql: String, bindInt64: Int64? = nil) throws -> Int {
        var stmt: OpaquePointer?
        try prepareLocked(sql, &stmt)
        defer { sqlite3_finalize(stmt) }
        if let val = bindInt64 {
            sqlite3_bind_int64(stmt, 1, val)
        }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int64(stmt, 0))
        }
        return 0
    }

    private func execLocked(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite exec failed"
            sqlite3_free(errMsg)
            throw ReviewStoreError.databaseError(msg)
        }
    }

    private func prepareLocked(_ sql: String, _ stmt: inout OpaquePointer?) throws {
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            throw lastErrorLocked()
        }
    }

    private func lastErrorLocked() -> ReviewStoreError {
        let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
        return .databaseError(msg)
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, value, -1, SQLITE_TRANSIENT)
    }

    private func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: cStr)
    }
}
