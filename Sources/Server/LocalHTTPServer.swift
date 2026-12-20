import Foundation
import Network

public final class LocalHTTPServer: @unchecked Sendable {
    private let store: any ReviewStore
    private let webRoot: URL
    private let requestedPort: UInt16
    private let onCollectionChanged: @Sendable () -> Void
    private let onSettingsChanged: @Sendable (AppSettings) -> Void
    private let onTriggerPopup: @Sendable () -> Bool

    private let queue = DispatchQueue(label: "dev.abdus.apps.flashdrop.http", qos: .userInitiated)
    private var listener: NWListener?
    private(set) public var boundPort: UInt16 = 0

    public init(
        store: any ReviewStore,
        webRoot: URL,
        port: UInt16 = 48321,
        onCollectionChanged: @escaping @Sendable () -> Void = {},
        onSettingsChanged: @escaping @Sendable (AppSettings) -> Void = { _ in },
        onTriggerPopup: @escaping @Sendable () -> Bool = { false }
    ) {
        self.store = store
        self.webRoot = webRoot
        self.requestedPort = port
        self.onCollectionChanged = onCollectionChanged
        self.onSettingsChanged = onSettingsChanged
        self.onTriggerPopup = onTriggerPopup
    }

    public var baseURL: URL {
        URL(string: "http://127.0.0.1:\(boundPort)")!
    }

    public func start() throws {
        do {
            try startListener(on: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        } catch {
            // Fall back to an ephemeral localhost port if the default port is busy.
            try startListener(on: .any)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func startListener(on port: NWEndpoint.Port) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)

        let listener = try NWListener(using: params)
        let readySemaphore = DispatchSemaphore(value: 0)
        var startError: Error?

        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let actualPort = listener.port?.rawValue {
                    self?.boundPort = actualPort
                }
                readySemaphore.signal()
            case .failed(let err):
                startError = err
                readySemaphore.signal()
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        listener.start(queue: queue)
        readySemaphore.wait()

        if let err = startError {
            listener.cancel()
            throw err
        }
        self.listener = listener
    }

    // MARK: - Connection & HTTP Parsing

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(connection: connection, buffer: Data())
    }

    private func receiveRequest(connection: NWConnection, buffer: Data) {
        let maxRequestBytes = 5 * 1024 * 1024
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                connection.cancel()
                return
            }

            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let chunk = data {
                accumulated.append(chunk)
            }

            if accumulated.count > maxRequestBytes {
                self.sendResponse(connection, HTTPResponse.json(status: 413, body: ["error": "Request too large"]))
                return
            }

            if let headerRange = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = accumulated.subdata(in: 0..<headerRange.lowerBound)
                let bodyStart = headerRange.upperBound
                let contentLength = self.parseContentLength(headerData: headerData)

                if accumulated.count >= bodyStart + contentLength {
                    let bodyData = accumulated.subdata(in: bodyStart..<(bodyStart + contentLength))
                    let response = self.route(headerData: headerData, body: bodyData)
                    self.sendResponse(connection, response)
                    return
                }
            }

            if isComplete {
                connection.cancel()
                return
            }

            self.receiveRequest(connection: connection, buffer: accumulated)
        }
    }

    private func parseContentLength(headerData: Data) -> Int {
        guard let headerString = String(data: headerData, encoding: .utf8) else { return 0 }
        for line in headerString.split(separator: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                return Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        return 0
    }

    private func route(headerData: Data, body: Data) -> HTTPResponse {
        guard let headerString = String(data: headerData, encoding: .utf8),
              let requestLine = headerString.split(separator: "\r\n").first else {
            return .json(status: 400, body: ["error": "Malformed HTTP request"])
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            return .json(status: 400, body: ["error": "Invalid request line"])
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let components = URLComponents(string: "http://127.0.0.1" + rawTarget)
        let path = components?.path ?? rawTarget
        let queryItems = components?.queryItems ?? []

        if method == "OPTIONS" {
            return HTTPResponse(status: 204, contentType: "text/plain", body: Data())
        }

        do {
            // Static web UI routes
            if method == "GET" {
                switch path {
                case "/":
                    return serveStatic("index.html", contentType: "text/html; charset=utf-8")
                case "/styles.css":
                    return serveStatic("styles.css", contentType: "text/css; charset=utf-8")
                case "/app.js":
                    return serveStatic("app.js", contentType: "application/javascript; charset=utf-8")
                case "/vendor/alpine.min.js":
                    return serveStatic("vendor/alpine.min.js", contentType: "application/javascript; charset=utf-8")
                default:
                    if isCardEditPagePath(path) {
                        return serveStatic("index.html", contentType: "text/html; charset=utf-8")
                    }
                    break
                }
            }

            // REST API routes
            if method == "GET" && path == "/api/health" {
                let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
                return .jsonEncodable(status: 200, value: HealthResponse(ok: true, version: version))
            }

            if method == "GET" && path == "/api/stats" {
                let now = Int64(Date().timeIntervalSince1970)
                let stats = try store.stats(now: now)
                return .jsonEncodable(status: 200, value: stats)
            }

            if method == "GET" && path == "/api/settings" {
                let settings = try store.loadSettings()
                return .jsonEncodable(status: 200, value: settings)
            }

            if method == "PUT" && path == "/api/settings" {
                let incoming = try JSONDecoder().decode(AppSettings.self, from: body)
                let saved = try store.saveSettings(incoming)
                onSettingsChanged(saved)
                return .jsonEncodable(status: 200, value: saved)
            }

            if method == "GET" && path == "/api/decks" {
                let now = Int64(Date().timeIntervalSince1970)
                let decks = try store.listDecks(now: now)
                return .jsonEncodable(status: 200, value: decks)
            }

            if method == "POST" && path == "/api/decks" {
                let input = try JSONDecoder().decode(DeckInput.self, from: body)
                let deck = try store.createDeck(name: input.name)
                onCollectionChanged()
                return .jsonEncodable(status: 201, value: deck)
            }

            if path.hasPrefix("/api/decks/") {
                let suffix = String(path.dropFirst("/api/decks/".count))
                if let id = Int64(suffix) {
                    switch method {
                    case "PUT":
                        let input = try JSONDecoder().decode(DeckInput.self, from: body)
                        guard let updated = try store.renameDeck(id: id, name: input.name) else {
                            return .json(status: 404, body: ["error": "Deck not found"])
                        }
                        onCollectionChanged()
                        return .jsonEncodable(status: 200, value: updated)
                    case "DELETE":
                        let deleted = try store.deleteDeck(id: id)
                        guard deleted else {
                            return .json(status: 404, body: ["error": "Deck not found"])
                        }
                        onCollectionChanged()
                        return .jsonEncodable(status: 200, value: DeleteResponse(deleted: true))
                    default:
                        return .json(status: 405, body: ["error": "Method not allowed"])
                    }
                }
            }

            if method == "GET" && path == "/api/cards" {
                let deckId = queryItems.first(where: { $0.name == "deckId" })?.value.flatMap { Int64($0) }
                let q = queryItems.first(where: { $0.name == "q" })?.value
                let cards = try store.listCards(deckId: deckId, query: q)
                return .jsonEncodable(status: 200, value: cards)
            }

            if method == "POST" && path == "/api/cards" {
                let input = try JSONDecoder().decode(CardInput.self, from: body)
                let card = try store.createCard(
                    front: input.front,
                    hint: input.hint ?? "",
                    back: input.back,
                    deckId: input.deckId,
                    deckName: input.deck
                )
                onCollectionChanged()
                return .jsonEncodable(status: 201, value: card)
            }

            if method == "POST" && path == "/api/import" {
                let items: [CardInput]
                if let wrapped = try? JSONDecoder().decode(ImportPayload.self, from: body) {
                    items = wrapped.cards
                } else {
                    items = try JSONDecoder().decode([CardInput].self, from: body)
                }
                let imported = try store.importCards(items)
                onCollectionChanged()
                return .jsonEncodable(status: 201, value: ImportResponse(imported: imported))
            }

            if method == "POST" && path == "/api/trigger" {
                let shown = onTriggerPopup()
                return .jsonEncodable(status: 200, value: TriggerResponse(shown: shown))
            }

            // /api/cards/:id and /api/cards/:id/reset
            if path.hasPrefix("/api/cards/") {
                let suffix = String(path.dropFirst("/api/cards/".count))
                let segments = suffix.split(separator: "/")

                if segments.count == 2 && segments[1] == "reset" && method == "POST",
                   let id = Int64(segments[0]) {
                    let now = Int64(Date().timeIntervalSince1970)
                    guard let card = try store.resetCard(id: id, now: now) else {
                        return .json(status: 404, body: ["error": "Card not found"])
                    }
                    onCollectionChanged()
                    return .jsonEncodable(status: 200, value: card)
                }

                if segments.count == 1, let id = Int64(segments[0]) {
                    switch method {
                    case "GET":
                        guard let card = try store.getCard(id: id) else {
                            return .json(status: 404, body: ["error": "Card not found"])
                        }
                        return .jsonEncodable(status: 200, value: card)

                    case "PUT":
                        let input = try JSONDecoder().decode(CardInput.self, from: body)
                        guard let updated = try store.updateCard(
                            id: id,
                            front: input.front,
                            hint: input.hint ?? "",
                            back: input.back,
                            deckId: input.deckId,
                            deckName: input.deck
                        ) else {
                            return .json(status: 404, body: ["error": "Card not found"])
                        }
                        onCollectionChanged()
                        return .jsonEncodable(status: 200, value: updated)

                    case "DELETE":
                        let deleted = try store.deleteCard(id: id)
                        guard deleted else {
                            return .json(status: 404, body: ["error": "Card not found"])
                        }
                        onCollectionChanged()
                        return .jsonEncodable(status: 200, value: DeleteResponse(deleted: true))

                    default:
                        return .json(status: 405, body: ["error": "Method not allowed"])
                    }
                }
            }

            return .json(status: 404, body: ["error": "Not found"])
        } catch let err as ReviewStoreError {
            return .json(status: 400, body: ["error": err.localizedDescription])
        } catch {
            return .json(status: 400, body: ["error": error.localizedDescription])
        }
    }

    private func isCardEditPagePath(_ path: String) -> Bool {
        let segments = path.split(separator: "/")
        return segments.count == 3
            && segments[0] == "cards"
            && Int64(segments[1]) != nil
            && segments[2] == "edit"
    }

    private func serveStatic(_ relativePath: String, contentType: String) -> HTTPResponse {
        let fileURL = webRoot.appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: fileURL) else {
            return .json(status: 404, body: ["error": "Asset not found: \(relativePath)"])
        }
        return HTTPResponse(status: 200, contentType: contentType, body: data)
    }

    private func sendResponse(_ connection: NWConnection, _ response: HTTPResponse) {
        let header = """
        HTTP/1.1 \(response.status) \(HTTPResponse.reasonPhrase(for: response.status))\r
        Content-Type: \(response.contentType)\r
        Content-Length: \(response.body.count)\r
        Cache-Control: no-store\r
        Connection: close\r
        \r\n
        """
        var payload = Data(header.utf8)
        payload.append(response.body)

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

private struct HealthResponse: Encodable {
    let ok: Bool
    let version: String
}

private struct ImportPayload: Decodable {
    let cards: [CardInput]
}

private struct ImportResponse: Encodable {
    let imported: Int
}

private struct TriggerResponse: Encodable {
    let shown: Bool
}

private struct DeleteResponse: Encodable {
    let deleted: Bool
}

private struct HTTPResponse {
    let status: Int
    let contentType: String
    let body: Data

    static func json(status: Int, body: [String: String]) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    static func jsonEncodable<T: Encodable>(status: Int, value: T) -> HTTPResponse {
        let encoder = JSONEncoder()
        let data = (try? encoder.encode(value)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    static func reasonPhrase(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        default: return "Error"
        }
    }
}
