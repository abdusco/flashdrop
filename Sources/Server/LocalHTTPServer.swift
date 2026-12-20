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
    private let router = HTTPRouter()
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
        registerRoutes()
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

    // MARK: - Routes

    private func registerRoutes() {
        // Static web UI
        router.get("/") { [unowned self] _ in
            serveStatic("index.html", contentType: "text/html; charset=utf-8")
        }
        router.get("/cards/:id/edit") { [unowned self] req in
            guard req.int64("id") != nil else { return .notFound() }
            return serveStatic("index.html", contentType: "text/html; charset=utf-8")
        }
        router.get("/styles.css") { [unowned self] _ in
            serveStatic("styles.css", contentType: "text/css; charset=utf-8")
        }
        router.get("/app.js") { [unowned self] _ in
            serveStatic("app.js", contentType: "application/javascript; charset=utf-8")
        }
        router.get("/vendor/alpine.min.js") { [unowned self] _ in
            serveStatic("vendor/alpine.min.js", contentType: "application/javascript; charset=utf-8")
        }

        // System
        router.get("/api/health") { _ in
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
            return .ok(HealthResponse(ok: true, version: version))
        }
        router.get("/api/stats") { [unowned self] _ in
            let now = Int64(Date().timeIntervalSince1970)
            return .ok(try store.stats(now: now))
        }
        router.get("/api/settings") { [unowned self] _ in
            return .ok(try store.loadSettings())
        }
        router.put("/api/settings") { [unowned self] req in
            let saved = try store.saveSettings(try req.decode(AppSettings.self))
            onSettingsChanged(saved)
            return .ok(saved)
        }
        router.post("/api/trigger") { [unowned self] _ in
            return .ok(TriggerResponse(shown: onTriggerPopup()))
        }

        // Decks
        router.get("/api/decks") { [unowned self] _ in
            let now = Int64(Date().timeIntervalSince1970)
            return .ok(try store.listDecks(now: now))
        }
        router.post("/api/decks") { [unowned self] req in
            let input = try req.decode(DeckInput.self)
            let deck = try store.createDeck(name: input.name)
            onCollectionChanged()
            return .created(deck)
        }
        router.put("/api/decks/:id") { [unowned self] req in
            guard let id = req.int64("id") else { return .notFound("Deck not found") }
            let input = try req.decode(DeckInput.self)
            guard let updated = try store.renameDeck(id: id, name: input.name) else {
                return .notFound("Deck not found")
            }
            onCollectionChanged()
            return .ok(updated)
        }
        router.delete("/api/decks/:id") { [unowned self] req in
            guard let id = req.int64("id"), try store.deleteDeck(id: id) else {
                return .notFound("Deck not found")
            }
            onCollectionChanged()
            return .ok(DeleteResponse(deleted: true))
        }

        // Cards
        router.get("/api/cards") { [unowned self] req in
            let now = Int64(Date().timeIntervalSince1970)
            let status = req.query["status"].flatMap(CardStatusFilter.init(rawValue:)) ?? .all
            let sort = req.query["sort"].flatMap(CardSortOrder.init(rawValue:)) ?? .due
            let limit = req.queryInt("limit") ?? 50
            let offset = req.queryInt("offset") ?? 0
            return .ok(try store.listCards(
                deckId: req.queryInt64("deckId"),
                query: req.query["q"],
                status: status,
                sort: sort,
                now: now,
                limit: limit,
                offset: offset
            ))
        }
        router.post("/api/cards") { [unowned self] req in
            let input = try req.decode(CardInput.self)
            let card = try store.createCard(
                front: input.front,
                hint: input.hint ?? "",
                back: input.back,
                deckId: input.deckId,
                deckName: input.deck
            )
            onCollectionChanged()
            return .created(card)
        }
        router.post("/api/import") { [unowned self] req in
            let items: [CardInput] = try (try? req.decode(ImportPayload.self).cards)
                ?? req.decode([CardInput].self)
            let imported = try store.importCards(items)
            onCollectionChanged()
            return .created(ImportResponse(imported: imported))
        }
        router.get("/api/cards/:id") { [unowned self] req in
            guard let id = req.int64("id"), let card = try store.getCard(id: id) else {
                return .notFound("Card not found")
            }
            return .ok(card)
        }
        router.put("/api/cards/:id") { [unowned self] req in
            guard let id = req.int64("id") else { return .notFound("Card not found") }
            let input = try req.decode(CardInput.self)
            guard let updated = try store.updateCard(
                id: id,
                front: input.front,
                hint: input.hint ?? "",
                back: input.back,
                deckId: input.deckId,
                deckName: input.deck
            ) else {
                return .notFound("Card not found")
            }
            onCollectionChanged()
            return .ok(updated)
        }
        router.delete("/api/cards/:id") { [unowned self] req in
            guard let id = req.int64("id"), try store.deleteCard(id: id) else {
                return .notFound("Card not found")
            }
            onCollectionChanged()
            return .ok(DeleteResponse(deleted: true))
        }
        router.post("/api/cards/:id/reset") { [unowned self] req in
            let now = Int64(Date().timeIntervalSince1970)
            guard let id = req.int64("id"), let card = try store.resetCard(id: id, now: now) else {
                return .notFound("Card not found")
            }
            onCollectionChanged()
            return .ok(card)
        }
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
        let query = Dictionary(
            (components?.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            },
            uniquingKeysWith: { _, latest in latest }
        )

        return router.dispatch(method: method, path: path, query: query, body: body)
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

private struct HTTPRequest {
    let method: String
    let path: String
    let params: [String: String]
    let query: [String: String]
    let body: Data

    func int64(_ name: String) -> Int64? { params[name].flatMap(Int64.init) }
    func queryInt64(_ name: String) -> Int64? { query[name].flatMap(Int64.init) }
    func queryInt(_ name: String) -> Int? { query[name].flatMap(Int.init) }
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: body)
    }
}

private final class HTTPRouter {
    typealias Handler = (HTTPRequest) throws -> HTTPResponse

    private struct Route {
        let method: String
        let pattern: [String]
        let handler: Handler
    }

    private var routes: [Route] = []

    func get(_ path: String, _ handler: @escaping Handler)    { add("GET", path, handler) }
    func post(_ path: String, _ handler: @escaping Handler)   { add("POST", path, handler) }
    func put(_ path: String, _ handler: @escaping Handler)    { add("PUT", path, handler) }
    func delete(_ path: String, _ handler: @escaping Handler) { add("DELETE", path, handler) }

    func dispatch(method: String, path: String, query: [String: String], body: Data) -> HTTPResponse {
        if method == "OPTIONS" {
            return HTTPResponse(status: 204, contentType: "text/plain", body: Data())
        }

        let pathSegments = segments(of: path)
        var pathMatched = false

        for route in routes {
            guard let params = match(pattern: route.pattern, against: pathSegments) else { continue }
            pathMatched = true
            guard route.method == method else { continue }

            let req = HTTPRequest(method: method, path: path, params: params, query: query, body: body)
            do {
                return try route.handler(req)
            } catch {
                return .json(status: 400, body: ["error": error.localizedDescription])
            }
        }

        return pathMatched
            ? .json(status: 405, body: ["error": "Method not allowed"])
            : .notFound()
    }

    private func add(_ method: String, _ path: String, _ handler: @escaping Handler) {
        routes.append(Route(method: method, pattern: segments(of: path), handler: handler))
    }

    private func segments(of path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    private func match(pattern: [String], against path: [String]) -> [String: String]? {
        guard pattern.count == path.count else { return nil }
        var params: [String: String] = [:]
        for (pat, seg) in zip(pattern, path) {
            if pat.hasPrefix(":") {
                params[String(pat.dropFirst())] = seg
            } else if pat != seg {
                return nil
            }
        }
        return params
    }
}

private struct HTTPResponse {
    let status: Int
    let contentType: String
    let body: Data

    static func ok<T: Encodable>(_ value: T) -> HTTPResponse {
        .jsonEncodable(status: 200, value: value)
    }

    static func created<T: Encodable>(_ value: T) -> HTTPResponse {
        .jsonEncodable(status: 201, value: value)
    }

    static func notFound(_ message: String = "Not found") -> HTTPResponse {
        .json(status: 404, body: ["error": message])
    }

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
