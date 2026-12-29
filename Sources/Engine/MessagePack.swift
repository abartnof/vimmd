import Foundation

public enum MsgPackError: Error, CustomStringConvertible {
    case invalidHeader(UInt8)
    case invalidUTF8
    case unsupportedValue(String)

    public var description: String {
        switch self {
        case .invalidHeader(let byte):
            return String(format: "Invalid MessagePack header byte: 0x%02x", byte)
        case .invalidUTF8:
            return "Invalid UTF-8 sequence in MessagePack string"
        case .unsupportedValue(let detail):
            return "Unsupported MessagePack value: \(detail)"
        }
    }
}

public enum MsgPackValue: Equatable {
    case `nil`
    case bool(Bool)
    case int(Int64)
    case uint(UInt64)
    case double(Double)
    case string(String)
    case binary(Data)
    case array([MsgPackValue])
    case map([(MsgPackValue, MsgPackValue)])
    case ext(type: Int8, data: Data)

    public static func == (lhs: MsgPackValue, rhs: MsgPackValue) -> Bool {
        switch (lhs, rhs) {
        case (.nil, .nil):
            return true
        case (.bool(let a), .bool(let b)):
            return a == b
        case (.int(let a), .int(let b)):
            return a == b
        case (.uint(let a), .uint(let b)):
            return a == b
        case (.double(let a), .double(let b)):
            return a == b
        case (.string(let a), .string(let b)):
            return a == b
        case (.binary(let a), .binary(let b)):
            return a == b
        case (.array(let a), .array(let b)):
            return a == b
        case (.map(let a), .map(let b)):
            guard a.count == b.count else { return false }
            for i in 0..<a.count {
                if a[i].0 != b[i].0 || a[i].1 != b[i].1 {
                    return false
                }
            }
            return true
        case (.ext(let t1, let d1), .ext(let t2, let d2)):
            return t1 == t2 && d1 == d2
        default:
            return false
        }
    }

    // MARK: - Convenience Accessors

    public var asInt64: Int64? {
        switch self {
        case .int(let v):
            return v
        case .uint(let v):
            return Int64(exactly: v)
        default:
            return nil
        }
    }

    public var asInt: Int? {
        return asInt64.flatMap { Int(exactly: $0) }
    }

    public var asBool: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    public var asString: String? {
        if case .string(let v) = self { return v }
        return nil
    }

    public var asUTF8String: String? {
        switch self {
        case .string(let v):
            return v
        case .binary(let data):
            return String(data: data, encoding: .utf8)
        default:
            return nil
        }
    }

    public var asData: Data? {
        if case .binary(let v) = self { return v }
        return nil
    }

    public var asArray: [MsgPackValue]? {
        if case .array(let v) = self { return v }
        return nil
    }

    public var asMap: [(MsgPackValue, MsgPackValue)]? {
        if case .map(let v) = self { return v }
        return nil
    }

    public subscript(key: String) -> MsgPackValue? {
        guard case .map(let entries) = self else { return nil }
        for (k, v) in entries {
            if case .string(let ks) = k, ks == key {
                return v
            }
        }
        return nil
    }

    // MARK: - Encoding

    public static func encode(_ value: MsgPackValue) -> Data {
        var out = Data()
        encode(value, into: &out)
        return out
    }

    private static func encode(_ value: MsgPackValue, into out: inout Data) {
        switch value {
        case .nil:
            out.append(0xc0)

        case .bool(let b):
            out.append(b ? 0xc3 : 0xc2)

        case .int(let v):
            if v >= 0 && v <= 0x7f {
                out.append(UInt8(v))
            } else if v >= -32 && v < 0 {
                out.append(UInt8(bitPattern: Int8(v)))
            } else if v >= Int64(Int8.min) && v <= Int64(Int8.max) {
                out.append(0xd0)
                out.append(UInt8(bitPattern: Int8(v)))
            } else if v >= Int64(Int16.min) && v <= Int64(Int16.max) {
                out.append(0xd1)
                appendBigEndian(UInt16(bitPattern: Int16(v)), to: &out)
            } else if v >= Int64(Int32.min) && v <= Int64(Int32.max) {
                out.append(0xd2)
                appendBigEndian(UInt32(bitPattern: Int32(v)), to: &out)
            } else {
                out.append(0xd3)
                appendBigEndian(UInt64(bitPattern: v), to: &out)
            }

        case .uint(let v):
            if v <= 0x7f {
                out.append(UInt8(v))
            } else if v <= UInt64(UInt8.max) {
                out.append(0xcc)
                out.append(UInt8(v))
            } else if v <= UInt64(UInt16.max) {
                out.append(0xcd)
                appendBigEndian(UInt16(v), to: &out)
            } else if v <= UInt64(UInt32.max) {
                out.append(0xce)
                appendBigEndian(UInt32(v), to: &out)
            } else {
                out.append(0xcf)
                appendBigEndian(v, to: &out)
            }

        case .double(let d):
            out.append(0xcb)
            appendBigEndian(d.bitPattern, to: &out)

        case .string(let s):
            let utf8 = s.utf8
            let count = utf8.count
            if count <= 31 {
                out.append(0xa0 | UInt8(count))
            } else if count <= Int(UInt8.max) {
                out.append(0xd9)
                out.append(UInt8(count))
            } else if count <= Int(UInt16.max) {
                out.append(0xda)
                appendBigEndian(UInt16(count), to: &out)
            } else {
                out.append(0xdb)
                appendBigEndian(UInt32(truncatingIfNeeded: count), to: &out)
            }
            out.append(contentsOf: utf8)

        case .binary(let data):
            let count = data.count
            if count <= Int(UInt8.max) {
                out.append(0xc4)
                out.append(UInt8(count))
            } else if count <= Int(UInt16.max) {
                out.append(0xc5)
                appendBigEndian(UInt16(count), to: &out)
            } else {
                out.append(0xc6)
                appendBigEndian(UInt32(truncatingIfNeeded: count), to: &out)
            }
            out.append(data)

        case .array(let items):
            let count = items.count
            if count <= 15 {
                out.append(0x90 | UInt8(count))
            } else if count <= Int(UInt16.max) {
                out.append(0xdc)
                appendBigEndian(UInt16(count), to: &out)
            } else {
                out.append(0xdd)
                appendBigEndian(UInt32(truncatingIfNeeded: count), to: &out)
            }
            for item in items {
                encode(item, into: &out)
            }

        case .map(let entries):
            let count = entries.count
            if count <= 15 {
                out.append(0x80 | UInt8(count))
            } else if count <= Int(UInt16.max) {
                out.append(0xde)
                appendBigEndian(UInt16(count), to: &out)
            } else {
                out.append(0xdf)
                appendBigEndian(UInt32(truncatingIfNeeded: count), to: &out)
            }
            for (k, v) in entries {
                encode(k, into: &out)
                encode(v, into: &out)
            }

        case .ext(let type, let data):
            let count = data.count
            switch count {
            case 1:
                out.append(0xd4)
            case 2:
                out.append(0xd5)
            case 4:
                out.append(0xd6)
            case 8:
                out.append(0xd7)
            case 16:
                out.append(0xd8)
            case 0...Int(UInt8.max):
                out.append(0xc7)
                out.append(UInt8(count))
            case 0...Int(UInt16.max):
                out.append(0xc8)
                appendBigEndian(UInt16(count), to: &out)
            default:
                out.append(0xc9)
                appendBigEndian(UInt32(truncatingIfNeeded: count), to: &out)
            }
            out.append(UInt8(bitPattern: type))
            out.append(data)
        }
    }

    private static func appendBigEndian<T: FixedWidthInteger>(_ value: T, to out: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
    }

    // MARK: - Decoding

    /// Decodes the next complete value starting at `offset` (relative to data.startIndex).
    /// Returns nil (leaving `offset` unchanged) if `data` does not yet contain a complete value.
    /// Throws MsgPackError on invalid format byte (e.g. 0xc1).
    public static func decodeNext(from data: Data, offset: inout Int) throws -> MsgPackValue? {
        let saved = offset
        do {
            guard let value = try decodeValue(from: data, offset: &offset) else {
                offset = saved
                return nil
            }
            return value
        } catch {
            offset = saved
            throw error
        }
    }

    private static func decodeValue(from data: Data, offset: inout Int) throws -> MsgPackValue? {
        guard let header = readUInt8(from: data, offset: &offset) else { return nil }

        switch header {
        case 0x00...0x7f:
            return .uint(UInt64(header))

        case 0x80...0x8f:
            let count = Int(header & 0x0f)
            return try decodeMap(count: count, from: data, offset: &offset)

        case 0x90...0x9f:
            let count = Int(header & 0x0f)
            return try decodeArray(count: count, from: data, offset: &offset)

        case 0xa0...0xbf:
            let count = Int(header & 0x1f)
            return decodeString(count: count, from: data, offset: &offset)

        case 0xc0:
            return .nil

        case 0xc1:
            throw MsgPackError.invalidHeader(header)

        case 0xc2:
            return .bool(false)

        case 0xc3:
            return .bool(true)

        case 0xc4:
            guard let count = readUInt8(from: data, offset: &offset) else { return nil }
            return decodeBinary(count: Int(count), from: data, offset: &offset)

        case 0xc5:
            guard let count = readUInt16(from: data, offset: &offset) else { return nil }
            return decodeBinary(count: Int(count), from: data, offset: &offset)

        case 0xc6:
            guard let count = readUInt32(from: data, offset: &offset) else { return nil }
            return decodeBinary(count: Int(count), from: data, offset: &offset)

        case 0xc7:
            guard let count = readUInt8(from: data, offset: &offset) else { return nil }
            return decodeExt(count: Int(count), from: data, offset: &offset)

        case 0xc8:
            guard let count = readUInt16(from: data, offset: &offset) else { return nil }
            return decodeExt(count: Int(count), from: data, offset: &offset)

        case 0xc9:
            guard let count = readUInt32(from: data, offset: &offset) else { return nil }
            return decodeExt(count: Int(count), from: data, offset: &offset)

        case 0xca:
            guard let bits = readUInt32(from: data, offset: &offset) else { return nil }
            return .double(Double(Float(bitPattern: bits)))

        case 0xcb:
            guard let bits = readUInt64(from: data, offset: &offset) else { return nil }
            return .double(Double(bitPattern: bits))

        case 0xcc:
            guard let v = readUInt8(from: data, offset: &offset) else { return nil }
            return .uint(UInt64(v))

        case 0xcd:
            guard let v = readUInt16(from: data, offset: &offset) else { return nil }
            return .uint(UInt64(v))

        case 0xce:
            guard let v = readUInt32(from: data, offset: &offset) else { return nil }
            return .uint(UInt64(v))

        case 0xcf:
            guard let v = readUInt64(from: data, offset: &offset) else { return nil }
            return .uint(v)

        case 0xd0:
            guard let v = readUInt8(from: data, offset: &offset) else { return nil }
            return .int(Int64(Int8(bitPattern: v)))

        case 0xd1:
            guard let v = readUInt16(from: data, offset: &offset) else { return nil }
            return .int(Int64(Int16(bitPattern: v)))

        case 0xd2:
            guard let v = readUInt32(from: data, offset: &offset) else { return nil }
            return .int(Int64(Int32(bitPattern: v)))

        case 0xd3:
            guard let v = readUInt64(from: data, offset: &offset) else { return nil }
            return .int(Int64(bitPattern: v))

        case 0xd4:
            return decodeExt(count: 1, from: data, offset: &offset)

        case 0xd5:
            return decodeExt(count: 2, from: data, offset: &offset)

        case 0xd6:
            return decodeExt(count: 4, from: data, offset: &offset)

        case 0xd7:
            return decodeExt(count: 8, from: data, offset: &offset)

        case 0xd8:
            return decodeExt(count: 16, from: data, offset: &offset)

        case 0xd9:
            guard let count = readUInt8(from: data, offset: &offset) else { return nil }
            return decodeString(count: Int(count), from: data, offset: &offset)

        case 0xda:
            guard let count = readUInt16(from: data, offset: &offset) else { return nil }
            return decodeString(count: Int(count), from: data, offset: &offset)

        case 0xdb:
            guard let count = readUInt32(from: data, offset: &offset) else { return nil }
            return decodeString(count: Int(count), from: data, offset: &offset)

        case 0xdc:
            guard let count = readUInt16(from: data, offset: &offset) else { return nil }
            return try decodeArray(count: Int(count), from: data, offset: &offset)

        case 0xdd:
            guard let count = readUInt32(from: data, offset: &offset) else { return nil }
            return try decodeArray(count: Int(count), from: data, offset: &offset)

        case 0xde:
            guard let count = readUInt16(from: data, offset: &offset) else { return nil }
            return try decodeMap(count: Int(count), from: data, offset: &offset)

        case 0xdf:
            guard let count = readUInt32(from: data, offset: &offset) else { return nil }
            return try decodeMap(count: Int(count), from: data, offset: &offset)

        case 0xe0...0xff:
            return .int(Int64(Int8(bitPattern: header)))

        default:
            throw MsgPackError.invalidHeader(header)
        }
    }

    private static func readUInt8(from data: Data, offset: inout Int) -> UInt8? {
        guard offset < data.count else { return nil }
        let idx = data.startIndex + offset
        offset += 1
        return data[idx]
    }

    private static func readUInt16(from data: Data, offset: inout Int) -> UInt16? {
        guard data.count - offset >= 2 else { return nil }
        let idx = data.startIndex + offset
        offset += 2
        return (UInt16(data[idx]) << 8) | UInt16(data[idx + 1])
    }

    private static func readUInt32(from data: Data, offset: inout Int) -> UInt32? {
        guard data.count - offset >= 4 else { return nil }
        let idx = data.startIndex + offset
        offset += 4
        return (UInt32(data[idx]) << 24)
            | (UInt32(data[idx + 1]) << 16)
            | (UInt32(data[idx + 2]) << 8)
            | UInt32(data[idx + 3])
    }

    private static func readUInt64(from data: Data, offset: inout Int) -> UInt64? {
        guard data.count - offset >= 8 else { return nil }
        let idx = data.startIndex + offset
        offset += 8
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(data[idx + i])
        }
        return value
    }

    private static func decodeString(count: Int, from data: Data, offset: inout Int) -> MsgPackValue? {
        guard data.count - offset >= count else { return nil }
        let start = data.startIndex + offset
        let end = start + count
        offset += count
        let slice = data[start..<end]
        let str = String(data: slice, encoding: .utf8) ?? String(decoding: slice, as: UTF8.self)
        return .string(str)
    }

    private static func decodeBinary(count: Int, from data: Data, offset: inout Int) -> MsgPackValue? {
        guard data.count - offset >= count else { return nil }
        let start = data.startIndex + offset
        let end = start + count
        offset += count
        return .binary(Data(data[start..<end]))
    }

    private static func decodeExt(count: Int, from data: Data, offset: inout Int) -> MsgPackValue? {
        guard data.count - offset >= count + 1 else { return nil }
        let typeIdx = data.startIndex + offset
        let type = Int8(bitPattern: data[typeIdx])
        let dataStart = typeIdx + 1
        let dataEnd = dataStart + count
        offset += count + 1
        return .ext(type: type, data: Data(data[dataStart..<dataEnd]))
    }

    private static func decodeArray(count: Int, from data: Data, offset: inout Int) throws -> MsgPackValue? {
        var items: [MsgPackValue] = []
        items.reserveCapacity(min(count, 64))
        for _ in 0..<count {
            guard let item = try decodeValue(from: data, offset: &offset) else { return nil }
            items.append(item)
        }
        return .array(items)
    }

    private static func decodeMap(count: Int, from data: Data, offset: inout Int) throws -> MsgPackValue? {
        var entries: [(MsgPackValue, MsgPackValue)] = []
        entries.reserveCapacity(min(count, 64))
        for _ in 0..<count {
            guard let key = try decodeValue(from: data, offset: &offset),
                  let val = try decodeValue(from: data, offset: &offset) else {
                return nil
            }
            entries.append((key, val))
        }
        return .map(entries)
    }
}
