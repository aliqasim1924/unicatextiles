import Foundation

/// Minimal AMF0 (Action Message Format) encoder/decoder — the serialisation RTMP uses for commands.
enum AMF0Value {
    case number(Double)
    case bool(Bool)
    case string(String)
    case object([(String, AMF0Value)])
    case ecmaArray([(String, AMF0Value)])
    case array([AMF0Value])
    case null
    case undefined

    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var number: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    var properties: [(String, AMF0Value)]? {
        switch self {
        case .object(let p), .ecmaArray(let p): return p
        default: return nil
        }
    }

    subscript(key: String) -> AMF0Value? {
        properties?.first(where: { $0.0 == key })?.1
    }
}

struct AMF0Writer {
    private(set) var bytes: [UInt8] = []

    mutating func write(_ v: AMF0Value) {
        switch v {
        case .number(let n):
            bytes.append(0x00)
            appendBE64(n.bitPattern)
        case .bool(let b):
            bytes.append(0x01)
            bytes.append(b ? 1 : 0)
        case .string(let s):
            let utf8 = Array(s.utf8)
            if utf8.count > 0xFFFF {
                bytes.append(0x0C)
                appendBE32(UInt32(utf8.count))
            } else {
                bytes.append(0x02)
                appendBE16(UInt16(utf8.count))
            }
            bytes.append(contentsOf: utf8)
        case .object(let props):
            bytes.append(0x03)
            writeProps(props)
        case .ecmaArray(let props):
            bytes.append(0x08)
            appendBE32(UInt32(props.count))
            writeProps(props)
        case .array(let items):
            bytes.append(0x0A)
            appendBE32(UInt32(items.count))
            items.forEach { write($0) }
        case .null:
            bytes.append(0x05)
        case .undefined:
            bytes.append(0x06)
        }
    }

    mutating func write(_ values: [AMF0Value]) {
        values.forEach { write($0) }
    }

    private mutating func writeProps(_ props: [(String, AMF0Value)]) {
        for (k, v) in props {
            let key = Array(k.utf8)
            appendBE16(UInt16(key.count))
            bytes.append(contentsOf: key)
            write(v)
        }
        bytes.append(contentsOf: [0x00, 0x00, 0x09])
    }

    private mutating func appendBE16(_ v: UInt16) {
        bytes.append(UInt8(v >> 8))
        bytes.append(UInt8(v & 0xFF))
    }

    private mutating func appendBE32(_ v: UInt32) {
        for shift in stride(from: 24, through: 0, by: -8) { bytes.append(UInt8((v >> UInt32(shift)) & 0xFF)) }
    }

    private mutating func appendBE64(_ v: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8((v >> UInt64(shift)) & 0xFF)) }
    }
}

struct AMF0Reader {
    private let b: [UInt8]
    private var p = 0

    init(_ bytes: [UInt8]) { b = bytes }

    mutating func readAll() -> [AMF0Value] {
        var out: [AMF0Value] = []
        while p < b.count, let v = readValue() { out.append(v) }
        return out
    }

    private mutating func readValue() -> AMF0Value? {
        guard p < b.count else { return nil }
        let marker = b[p]
        p += 1
        switch marker {
        case 0x00:
            guard let bits = readBE(8) else { return nil }
            return .number(Double(bitPattern: bits))
        case 0x01:
            guard p < b.count else { return nil }
            defer { p += 1 }
            return .bool(b[p] != 0)
        case 0x02:
            guard let s = readString(lengthBytes: 2) else { return nil }
            return .string(s)
        case 0x03:
            guard let props = readProps() else { return nil }
            return .object(props)
        case 0x05:
            return .null
        case 0x06:
            return .undefined
        case 0x08:
            guard readBE(4) != nil, let props = readProps() else { return nil }
            return .ecmaArray(props)
        case 0x0A:
            guard let count = readBE(4) else { return nil }
            var items: [AMF0Value] = []
            for _ in 0..<count {
                guard let v = readValue() else { return nil }
                items.append(v)
            }
            return .array(items)
        case 0x0B: // date: 8-byte double + 2-byte timezone
            guard let bits = readBE(8), readBE(2) != nil else { return nil }
            return .number(Double(bitPattern: bits))
        case 0x0C:
            guard let s = readString(lengthBytes: 4) else { return nil }
            return .string(s)
        default:
            return nil
        }
    }

    private mutating func readProps() -> [(String, AMF0Value)]? {
        var props: [(String, AMF0Value)] = []
        while true {
            guard let key = readString(lengthBytes: 2) else { return nil }
            if key.isEmpty, p < b.count, b[p] == 0x09 {
                p += 1
                return props
            }
            guard let v = readValue() else { return nil }
            props.append((key, v))
        }
    }

    private mutating func readString(lengthBytes: Int) -> String? {
        guard let len = readBE(lengthBytes), p + Int(len) <= b.count else { return nil }
        let s = String(decoding: b[p..<(p + Int(len))], as: UTF8.self)
        p += Int(len)
        return s
    }

    private mutating func readBE(_ n: Int) -> UInt64? {
        guard p + n <= b.count else { return nil }
        var v: UInt64 = 0
        for i in 0..<n { v = (v << 8) | UInt64(b[p + i]) }
        p += n
        return v
    }
}
