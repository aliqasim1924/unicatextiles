import Foundation

enum FeedStatus: Equatable {
    case notConfigured
    case noMatch
    case connecting
    case live // realtime socket joined
    case polling // realtime down, REST polling keeps it updated
    case error(String)

    var label: String {
        switch self {
        case .notConfigured: return "Scorer not set up"
        case .noMatch: return "No match selected"
        case .connecting: return "Connecting…"
        case .live: return "Live"
        case .polling: return "Live (polling)"
        case .error(let m): return m
        }
    }
}

/// Follows one match row in Supabase. Uses Supabase Realtime (Phoenix websocket) for instant updates,
/// plus REST polling as a safety net, so the scorebar keeps updating on patchy mobile data.
final class ScoreFeed: NSObject, @unchecked Sendable {
    var onState: (@Sendable (OverlayState) -> Void)?
    var onStatus: (@Sendable (FeedStatus) -> Void)?

    private let queue = DispatchQueue(label: "score.feed")
    private let session = URLSession(configuration: .default)
    private var baseURL: URL?
    private var anonKey = ""
    private var matchId: String?
    private var generation = 0
    private var socket: URLSessionWebSocketTask?
    private var heartbeat: DispatchSourceTimer?
    private var pollTimer: DispatchSourceTimer?
    private var pollTicks = 0
    private var ref = 0
    private var realtimeJoined = false
    private var lastUpdatedAt: String?

    func configure(url: String, anonKey: String) {
        queue.async {
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            self.baseURL = trimmed.isEmpty ? nil : URL(string: trimmed)
            self.anonKey = anonKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    // MARK: - Match list

    func listMatches() async throws -> [MatchSummary] {
        let (base, key) = queue.sync { (baseURL, anonKey) }
        guard let base, !key.isEmpty else { throw FeedError.notConfigured }
        var comps = URLComponents(url: base.appendingPathComponent("rest/v1/matches"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "select", value: "id,title,status,updated_at,state"),
            URLQueryItem(name: "order", value: "updated_at.desc"),
            URLQueryItem(name: "limit", value: "30"),
        ]
        let (data, response) = try await session.data(for: Self.request(comps.url!, key: key))
        try Self.check(response, data)
        return try JSONDecoder().decode([MatchSummary].self, from: data)
    }

    // MARK: - Following a match

    func follow(matchId: String?) {
        queue.async {
            self.stopLocked()
            self.matchId = matchId
            self.lastUpdatedAt = nil
            guard self.baseURL != nil, !self.anonKey.isEmpty else {
                self.onStatus?(.notConfigured)
                return
            }
            guard let matchId, !matchId.isEmpty else {
                self.onStatus?(.noMatch)
                return
            }
            self.onStatus?(.connecting)
            self.fetchOnce()
            self.connectSocket(matchId: matchId, generation: self.generation)
            self.startPolling()
        }
    }

    func stop() {
        queue.async { self.stopLocked() }
    }

    private func stopLocked() {
        generation += 1
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        heartbeat?.cancel()
        heartbeat = nil
        pollTimer?.cancel()
        pollTimer = nil
        realtimeJoined = false
    }

    private func deliver(_ state: OverlayState) {
        // Every publish carries a fresh updatedAt; skip duplicates from realtime + polling.
        if let u = state.updatedAt, u == lastUpdatedAt { return }
        lastUpdatedAt = state.updatedAt
        onState?(state)
    }

    // MARK: REST polling (safety net)

    private func startPolling() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        pollTicks = 0
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.pollTicks += 1
            // Every 2 s while realtime is down; every 20 s as a sanity check when it's up.
            if !self.realtimeJoined || self.pollTicks % 10 == 0 { self.fetchOnce() }
        }
        t.resume()
        pollTimer = t
    }

    private func fetchOnce() {
        guard let base = baseURL, let matchId else { return }
        let gen = generation
        var comps = URLComponents(url: base.appendingPathComponent("rest/v1/matches"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "select", value: "state"), URLQueryItem(name: "id", value: "eq.\(matchId)")]
        session.dataTask(with: Self.request(comps.url!, key: anonKey)) { [weak self] data, response, error in
            guard let self else { return }
            self.queue.async {
                guard gen == self.generation else { return }
                if let error {
                    if !self.realtimeJoined { self.onStatus?(.error("Offline: \(error.localizedDescription)")) }
                    return
                }
                guard let data, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    self.onStatus?(.error("Scorer server error — check URL/key in Settings"))
                    return
                }
                guard let rows = try? JSONDecoder().decode([StateRow].self, from: data) else { return }
                guard let row = rows.first else {
                    self.onStatus?(.error("Match not found"))
                    return
                }
                if !self.realtimeJoined { self.onStatus?(.polling) }
                if let s = row.state { self.deliver(s) }
            }
        }.resume()
    }

    private struct StateRow: Decodable {
        var state: OverlayState?
    }

    // MARK: Realtime websocket (Phoenix protocol)

    private func connectSocket(matchId: String, generation gen: Int) {
        guard let base = baseURL, var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return }
        comps.scheme = comps.scheme == "http" ? "ws" : "wss"
        comps.path = "/realtime/v1/websocket"
        comps.queryItems = [URLQueryItem(name: "apikey", value: anonKey), URLQueryItem(name: "vsn", value: "1.0.0")]
        guard let url = comps.url else { return }
        let task = session.webSocketTask(with: url)
        socket = task
        task.resume()
        receive(task, generation: gen)

        let change: [String: Any] = ["event": "UPDATE", "schema": "public", "table": "matches", "filter": "id=eq.\(matchId)"]
        let broadcast: [String: Any] = ["ack": false, "self": false]
        let presence: [String: Any] = ["key": ""]
        let config: [String: Any] = [
            "broadcast": broadcast,
            "presence": presence,
            "postgres_changes": [change],
            "private": false,
        ]
        let payload: [String: Any] = ["config": config, "access_token": anonKey]
        let join: [String: Any] = [
            "topic": "realtime:match-\(matchId)",
            "event": "phx_join",
            "ref": nextRef(),
            "join_ref": "1",
            "payload": payload,
        ]
        send(task, join)

        heartbeat?.cancel()
        let hb = DispatchSource.makeTimerSource(queue: queue)
        hb.schedule(deadline: .now() + 25, repeating: 25)
        hb.setEventHandler { [weak self, weak task] in
            guard let self, let task else { return }
            let beat: [String: Any] = ["topic": "phoenix", "event": "heartbeat", "payload": [String: Any](), "ref": self.nextRef()]
            self.send(task, beat)
        }
        hb.resume()
        heartbeat = hb
    }

    private func nextRef() -> String {
        ref += 1
        return String(ref)
    }

    private func send(_ task: URLSessionWebSocketTask, _ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func receive(_ task: URLSessionWebSocketTask, generation gen: Int) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard gen == self.generation else { return }
                switch result {
                case .failure:
                    self.realtimeJoined = false
                    self.onStatus?(.polling)
                    // Reconnect the socket after a short pause; polling covers the gap.
                    self.queue.asyncAfter(deadline: .now() + 3) {
                        guard gen == self.generation, let id = self.matchId else { return }
                        self.connectSocket(matchId: id, generation: gen)
                    }
                case .success(let message):
                    var data: Data?
                    switch message {
                    case .string(let s): data = s.data(using: .utf8)
                    case .data(let d): data = d
                    @unknown default: break
                    }
                    if let data { self.handle(data) }
                    self.receive(task, generation: gen)
                }
            }
        }
    }

    private func handle(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = obj["event"] as? String else { return }
        let payload = obj["payload"] as? [String: Any]
        switch event {
        case "phx_reply":
            if (payload?["status"] as? String) == "ok", (obj["topic"] as? String)?.hasPrefix("realtime:match-") == true {
                realtimeJoined = true
                onStatus?(.live)
            }
        case "postgres_changes":
            guard let record = (payload?["data"] as? [String: Any])?["record"] as? [String: Any],
                  let state = record["state"], !(state is NSNull),
                  let stateData = try? JSONSerialization.data(withJSONObject: state),
                  let decoded = try? JSONDecoder().decode(OverlayState.self, from: stateData) else { return }
            deliver(decoded)
        case "phx_error", "phx_close":
            realtimeJoined = false
            onStatus?(.polling)
        default:
            break
        }
    }

    // MARK: Helpers

    enum FeedError: LocalizedError {
        case notConfigured
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "Add your Supabase URL and anon key in Settings first."
            case .http(let code, let body): return "Server error \(code): \(body)"
            }
        }
    }

    private static func request(_ url: URL, key: String) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 10)
        r.setValue(key, forHTTPHeaderField: "apikey")
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return r
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw FeedError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
    }
}
