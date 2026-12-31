import Foundation

/// Minimal protobuf wire-format writer/reader (varint + length-delimited only,
/// which is all the Android TV Remote v2 protocol needs).
struct ProtoWriter {
    private(set) var data = Data()

    mutating func varintField(_ field: Int, _ value: UInt64) {
        appendVarint(UInt64(field << 3 | 0))
        appendVarint(value)
    }

    mutating func int32Field(_ field: Int, _ value: Int32) {
        varintField(field, UInt64(bitPattern: Int64(value)))
    }

    mutating func bytesField(_ field: Int, _ value: Data) {
        appendVarint(UInt64(field << 3 | 2))
        appendVarint(UInt64(value.count))
        data.append(value)
    }

    mutating func stringField(_ field: Int, _ value: String) {
        bytesField(field, Data(value.utf8))
    }

    mutating func messageField(_ field: Int, _ body: ProtoWriter) {
        bytesField(field, body.data)
    }

    private mutating func appendVarint(_ value: UInt64) {
        var v = value
        while true {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            data.append(byte)
            if v == 0 { break }
        }
    }

    static func framed(_ body: Data) -> Data {
        var out = Data()
        var v = UInt64(body.count)
        while true {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
            if v == 0 { break }
        }
        out.append(body)
        return out
    }
}

enum ProtoValue {
    case varint(UInt64)
    case bytes(Data)
}

struct ProtoReader {
    static func parse(_ data: Data) -> [Int: [ProtoValue]] {
        var fields: [Int: [ProtoValue]] = [:]
        var index = data.startIndex
        func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while index < data.endIndex {
                let byte = data[index]
                index += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }
        while index < data.endIndex {
            guard let tag = readVarint() else { break }
            let field = Int(tag >> 3)
            let wire = Int(tag & 0x7)
            switch wire {
            case 0:
                guard let v = readVarint() else { return fields }
                fields[field, default: []].append(.varint(v))
            case 2:
                guard let len = readVarint(), len <= UInt64(data.distance(from: index, to: data.endIndex)) else { return fields }
                let end = data.index(index, offsetBy: Int(len))
                fields[field, default: []].append(.bytes(Data(data[index..<end])))
                index = end
            case 1:
                guard data.distance(from: index, to: data.endIndex) >= 8 else { return fields }
                index = data.index(index, offsetBy: 8)
            case 5:
                guard data.distance(from: index, to: data.endIndex) >= 4 else { return fields }
                index = data.index(index, offsetBy: 4)
            default:
                return fields
            }
        }
        return fields
    }
}

extension Dictionary where Key == Int, Value == [ProtoValue] {
    func firstVarint(_ field: Int) -> UInt64? {
        guard let values = self[field] else { return nil }
        for v in values { if case .varint(let n) = v { return n } }
        return nil
    }
    func firstBytes(_ field: Int) -> Data? {
        guard let values = self[field] else { return nil }
        for v in values { if case .bytes(let d) = v { return d } }
        return nil
    }
    func hasField(_ field: Int) -> Bool { self[field] != nil }
}

/// Incremental decoder for varint-length-prefixed frames.
struct FrameDecoder {
    private var buffer = Data()
    mutating func append(_ chunk: Data) -> [Data] {
        buffer.append(chunk)
        var frames: [Data] = []
        while true {
            var length: UInt64 = 0
            var shift: UInt64 = 0
            var consumed = 0
            var complete = false
            for byte in buffer {
                consumed += 1
                length |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { complete = true; break }
                shift += 7
                if consumed > 5 { break }
            }
            guard complete else { break }
            guard length <= 1_048_576 else { buffer.removeAll(); break }
            let total = consumed + Int(length)
            guard buffer.count >= total else { break }
            let start = buffer.index(buffer.startIndex, offsetBy: consumed)
            let end = buffer.index(buffer.startIndex, offsetBy: total)
            frames.append(Data(buffer[start..<end]))
            buffer.removeSubrange(buffer.startIndex..<end)
        }
        return frames
    }
}
