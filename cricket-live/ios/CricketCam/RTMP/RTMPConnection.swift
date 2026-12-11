import Foundation
import Network

/// A publish-only RTMP / RTMPS client (handshake, chunk stream, connect → createStream → publish).
/// All methods must be called on the `queue` passed to `init`; callbacks fire on that queue too.
final class RTMPConnection {
    enum Event {
        case publishing
        case failed(String)
    }

    var onEvent: ((Event) -> Void)?

    /// Bytes handed to the network stack but not yet written to the socket (the send backlog).
    private(set) var bytesInFlight = 0
    private(set) var streamId: UInt32 = 0

    private let queue: DispatchQueue
    private var connection: NWConnection?
    private var inBuf: [UInt8] = []
    private var handshakeDone = false
    private var closed = false
    private var isPublishing = false

    private var inChunkSize = 128
    private var outChunkSize = 128
    private var windowAckSize: UInt32 = 2_500_000
    private var bytesReceived: UInt64 = 0
    private var lastAckSent: UInt64 = 0

    private struct InHeader {
        var timestamp: UInt32 = 0
        var delta: UInt32 = 0
        var length = 0
        var type: UInt8 = 0
        var streamId: UInt32 = 0
        var extended = false
    }

    private var inHeaders: [UInt32: InHeader] = [:]
    private var inMessages: [UInt32: [UInt8]] = [:]

    private var transactionId: Double = 1
    private var pending: [Double: String] = [:]
    private var app = ""
    private var tcUrl = ""
    private var streamKey = ""

    // Chunk stream ids used for outgoing messages.
    static let csControl: UInt8 = 2
    static let csCommand: UInt8 = 3
    static let csData: UInt8 = 5
    static let csAudio: UInt8 = 6
    static let csVideo: UInt8 = 7

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func connect(url: String, key: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let comps = URLComponents(string: trimmed), let scheme = comps.scheme?.lowercased(), let host = comps.host,
              scheme == "rtmp" || scheme == "rtmps" else {
            fail("Invalid server URL — it should start with rtmp:// or rtmps://")
            return
        }
        let useTLS = scheme == "rtmps"
        let port = comps.port ?? (useTLS ? 443 : 1935)
        app = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        tcUrl = trimmed
        streamKey = key.trimmingCharacters(in: .whitespacesAndNewlines)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 10
        let params = useTLS ? NWParameters(tls: NWProtocolTLS.Options(), tcp: tcp) : NWParameters(tls: nil, tcp: tcp)
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            fail("Invalid port")
            return
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.startHandshake()
            case .waiting(let error):
                self.fail("Can't reach \(host): \(error.localizedDescription)")
            case .failed(let error):
                self.fail("Connection failed: \(error.localizedDescription)")
            default:
                break
            }
        }
        conn.start(queue: queue)

        // Give up if we're not publishing within 15 s.
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, !self.closed, !self.isPublishing else { return }
            self.fail("Timed out connecting to the server")
        }
    }

    func close() {
        closed = true
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
    }

    // MARK: - Media

    func sendVideo(_ payload: [UInt8], timestamp: UInt32) {
        sendMessage(csid: Self.csVideo, type: 9, streamId: streamId, timestamp: timestamp, payload: payload)
    }

    func sendAudio(_ payload: [UInt8], timestamp: UInt32) {
        sendMessage(csid: Self.csAudio, type: 8, streamId: streamId, timestamp: timestamp, payload: payload)
    }

    func sendMetadata(_ props: [(String, AMF0Value)]) {
        var w = AMF0Writer()
        w.write([.string("@setDataFrame"), .string("onMetaData"), .ecmaArray(props)])
        sendMessage(csid: Self.csData, type: 18, streamId: streamId, timestamp: 0, payload: w.bytes)
    }

    // MARK: - Handshake

    private func startHandshake() {
        var c0c1 = [UInt8](repeating: 0, count: 1537)
        c0c1[0] = 0x03
        for i in 9..<1537 { c0c1[i] = UInt8.random(in: 0...255) }
        send(Data(c0c1))
        receiveLoop()
    }

    private func receiveLoop() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.bytesReceived += UInt64(data.count)
                self.inBuf.append(contentsOf: data)
                self.process()
            }
            if let error {
                self.fail("Network error: \(error.localizedDescription)")
                return
            }
            if isComplete {
                self.fail("The server closed the connection (check the stream key)")
                return
            }
            self.receiveLoop()
        }
    }

    private func process() {
        if !handshakeDone {
            guard inBuf.count >= 1 + 1536 + 1536 else { return }
            let s1 = Array(inBuf[1..<1537])
            inBuf.removeFirst(3073)
            handshakeDone = true
            send(Data(s1)) // C2 echoes S1
            setChunkSize(4096)
            sendCommand("connect", extra: [
                .object([
                    ("app", .string(app)),
                    ("type", .string("nonprivate")),
                    ("flashVer", .string("FMLE/3.0 (compatible; FMSc/1.0)")),
                    ("swfUrl", .string(tcUrl)),
                    ("tcUrl", .string(tcUrl)),
                ]),
            ])
        }
        while !closed, parseChunk() {}
    }

    // MARK: - Incoming chunk stream

    private func parseChunk() -> Bool {
        let b = inBuf
        guard !b.isEmpty else { return false }
        let fmt = Int(b[0] >> 6)
        var csid = UInt32(b[0] & 0x3F)
        var p = 1
        if csid == 0 {
            guard b.count >= 2 else { return false }
            csid = 64 + UInt32(b[1])
            p = 2
        } else if csid == 1 {
            guard b.count >= 3 else { return false }
            csid = 64 + UInt32(b[1]) + UInt32(b[2]) * 256
            p = 3
        }
        var h = inHeaders[csid] ?? InHeader()
        let partial = inMessages[csid]
        let headerLen = [11, 7, 3, 0][fmt]
        guard b.count >= p + headerLen else { return false }
        var ts: UInt32 = 0
        if fmt <= 2 { ts = Self.be24(b, p) }
        if fmt <= 1 {
            h.length = Int(Self.be24(b, p + 3))
            h.type = b[p + 6]
        }
        if fmt == 0 { h.streamId = Self.le32(b, p + 7) }
        p += headerLen
        if fmt <= 2 { h.extended = ts == 0xFFFFFF }
        if h.extended {
            guard b.count >= p + 4 else { return false }
            ts = Self.be32(b, p)
            p += 4
        }
        switch fmt {
        case 0:
            h.timestamp = ts
            h.delta = 0
        case 1, 2:
            h.delta = ts
            h.timestamp &+= ts
        default:
            if partial == nil { h.timestamp &+= h.delta }
        }
        let have = partial?.count ?? 0
        let n = max(0, min(inChunkSize, h.length - have))
        guard b.count >= p + n else { return false }

        var msg = partial ?? []
        msg.append(contentsOf: b[p..<(p + n)])
        inBuf.removeFirst(p + n)
        inHeaders[csid] = h
        if msg.count >= h.length {
            inMessages[csid] = nil
            handleMessage(type: h.type, payload: msg)
        } else {
            inMessages[csid] = msg
        }
        if bytesReceived - lastAckSent >= UInt64(windowAckSize) {
            lastAckSent = bytesReceived
            sendMessage(csid: Self.csControl, type: 3, streamId: 0, timestamp: 0, payload: Self.be32Bytes(UInt32(truncatingIfNeeded: bytesReceived)))
        }
        return true
    }

    private func handleMessage(type: UInt8, payload: [UInt8]) {
        switch type {
        case 1: // Set Chunk Size
            if payload.count >= 4 { inChunkSize = max(1, Int(Self.be32(payload, 0) & 0x7FFF_FFFF)) }
        case 4: // User Control
            if payload.count >= 6, payload[0] == 0, payload[1] == 6 { // PingRequest → PingResponse
                sendMessage(csid: Self.csControl, type: 4, streamId: 0, timestamp: 0, payload: [0, 7] + Array(payload[2..<6]))
            }
        case 5: // Window Acknowledgement Size
            if payload.count >= 4 { windowAckSize = Self.be32(payload, 0) }
        case 6: // Set Peer Bandwidth → reply with our window size
            if payload.count >= 4 {
                sendMessage(csid: Self.csControl, type: 5, streamId: 0, timestamp: 0, payload: Array(payload[0..<4]))
            }
        case 20:
            handleCommand(AMF0Reader(payload).readAll())
        case 17: // AMF3 command: first byte is a format marker, rest is AMF0
            if payload.count > 1 { handleCommand(AMF0Reader(Array(payload[1...])).readAll()) }
        default:
            break
        }
    }

    private func handleCommand(_ values: [AMF0Value]) {
        guard let name = values.first?.string else { return }
        let txn = values.count > 1 ? (values[1].number ?? 0) : 0
        switch name {
        case "_result":
            let cmd = pending.removeValue(forKey: txn)
            if cmd == "connect" {
                sendCommand("releaseStream", extra: [.null, .string(streamKey)])
                sendCommand("FCPublish", extra: [.null, .string(streamKey)])
                sendCommand("createStream", extra: [.null])
            } else if cmd == "createStream" {
                if let id = values.dropFirst(2).compactMap({ $0.number }).first {
                    streamId = UInt32(id)
                    sendCommand("publish", extra: [.null, .string(streamKey), .string("live")], streamId: streamId)
                } else {
                    fail("Server did not return a stream id")
                }
            }
        case "_error":
            let cmd = pending.removeValue(forKey: txn)
            if cmd == "connect" || cmd == "createStream" || cmd == "publish" {
                fail("Server rejected \(cmd ?? "request"): \(Self.describe(values))")
            }
        case "onStatus":
            let info = values.last
            let code = info?["code"]?.string ?? ""
            let level = info?["level"]?.string ?? ""
            if code == "NetStream.Publish.Start" {
                pending = pending.filter { $0.value != "publish" }
                isPublishing = true
                onEvent?(.publishing)
            } else if level == "error" || code.contains("Failed") || code.contains("BadName") || code.contains("Rejected") {
                fail("\(code) \(info?["description"]?.string ?? "")")
            }
        default:
            break
        }
    }

    private static func describe(_ values: [AMF0Value]) -> String {
        for v in values.reversed() {
            if let d = v["description"]?.string { return d }
            if let c = v["code"]?.string { return c }
        }
        return "unknown error"
    }

    // MARK: - Outgoing

    private func setChunkSize(_ size: Int) {
        sendMessage(csid: Self.csControl, type: 1, streamId: 0, timestamp: 0, payload: Self.be32Bytes(UInt32(size)))
        outChunkSize = size
    }

    private func sendCommand(_ name: String, extra: [AMF0Value], streamId: UInt32 = 0) {
        let txn = transactionId
        transactionId += 1
        pending[txn] = name
        var w = AMF0Writer()
        w.write(.string(name))
        w.write(.number(txn))
        w.write(extra)
        sendMessage(csid: streamId == 0 ? Self.csCommand : Self.csData, type: 20, streamId: streamId, timestamp: 0, payload: w.bytes)
    }

    private func sendMessage(csid: UInt8, type: UInt8, streamId: UInt32, timestamp: UInt32, payload: [UInt8]) {
        guard !closed else { return }
        let extended = timestamp >= 0xFFFFFF
        var out = [UInt8]()
        out.reserveCapacity(payload.count + 16 + (payload.count / outChunkSize) * 5)
        out.append(csid & 0x3F) // fmt 0
        Self.append24(&out, extended ? 0xFFFFFF : timestamp)
        Self.append24(&out, UInt32(payload.count))
        out.append(type)
        out.append(UInt8(streamId & 0xFF))
        out.append(UInt8((streamId >> 8) & 0xFF))
        out.append(UInt8((streamId >> 16) & 0xFF))
        out.append(UInt8((streamId >> 24) & 0xFF))
        if extended { out.append(contentsOf: Self.be32Bytes(timestamp)) }
        var offset = 0
        while offset < payload.count {
            let n = min(outChunkSize, payload.count - offset)
            if offset > 0 {
                out.append(0xC0 | (csid & 0x3F)) // fmt 3 continuation
                if extended { out.append(contentsOf: Self.be32Bytes(timestamp)) }
            }
            out.append(contentsOf: payload[offset..<(offset + n)])
            offset += n
        }
        send(Data(out))
    }

    private func send(_ data: Data) {
        guard let connection, !closed else { return }
        let count = data.count
        bytesInFlight += count
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.bytesInFlight -= count
            if let error { self.fail("Send failed: \(error.localizedDescription)") }
        })
    }

    private func fail(_ message: String) {
        guard !closed else { return }
        close()
        onEvent?(.failed(message))
    }

    // MARK: - Byte helpers

    private static func be24(_ b: [UInt8], _ i: Int) -> UInt32 {
        (UInt32(b[i]) << 16) | (UInt32(b[i + 1]) << 8) | UInt32(b[i + 2])
    }

    private static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
    }

    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }

    static func be32Bytes(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func append24(_ out: inout [UInt8], _ v: UInt32) {
        out.append(UInt8((v >> 16) & 0xFF))
        out.append(UInt8((v >> 8) & 0xFF))
        out.append(UInt8(v & 0xFF))
    }
}
