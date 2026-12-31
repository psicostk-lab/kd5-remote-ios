import Foundation
import CryptoKit
import Security

/// Android TV Remote protocol v2 message builders/parsers.
/// Field numbers follow the Polo pairing proto and the remote message proto
/// used by the Android TV Remote Service (ports 6467/6466).
enum ATVProtocol {
    static let pairingPort: UInt16 = 6467
    static let remotePort: UInt16 = 6466
    static let serviceName = "atvremote"

    // Feature bits negotiated in RemoteConfigure.
    static let featurePing = 1
    static let featureKey = 2
    static let featureIME = 4
    static let featurePower = 32
    static let featureVolume = 64
    static let featureAppLink = 512
    static let requestedFeatures = featurePing | featureKey | featureIME | featurePower | featureVolume | featureAppLink // 615

    // MARK: Pairing (port 6467)

    private static func pairingEnvelope(field: Int, body: ProtoWriter) -> Data {
        var writer = ProtoWriter()
        writer.varintField(1, 2)     // protocol_version
        writer.varintField(2, 200)   // STATUS_OK
        writer.messageField(field, body)
        return writer.data
    }

    static func pairingRequest(clientName: String) -> Data {
        var body = ProtoWriter()
        body.stringField(1, serviceName)
        body.stringField(2, clientName)
        return pairingEnvelope(field: 10, body: body)
    }

    private static func encoding() -> ProtoWriter {
        var writer = ProtoWriter()
        writer.varintField(1, 3) // ENCODING_TYPE_HEXADECIMAL
        writer.varintField(2, 6) // symbol_length
        return writer
    }

    static func pairingOptions() -> Data {
        var body = ProtoWriter()
        body.messageField(1, encoding()) // input_encodings
        body.varintField(3, 1)           // preferred_role = ROLE_TYPE_INPUT
        return pairingEnvelope(field: 20, body: body)
    }

    static func pairingConfiguration() -> Data {
        var body = ProtoWriter()
        body.messageField(1, encoding())
        body.varintField(2, 1) // client_role = ROLE_TYPE_INPUT
        return pairingEnvelope(field: 30, body: body)
    }

    static func pairingSecret(_ secret: Data) -> Data {
        var body = ProtoWriter()
        body.bytesField(1, secret)
        return pairingEnvelope(field: 40, body: body)
    }

    struct PairingReply {
        var status: Int
        var fields: [Int: [ProtoValue]]
        var serverName: String? {
            guard let ack = fields.firstBytes(11) else { return nil }
            let inner = ProtoReader.parse(ack)
            guard let name = inner.firstBytes(1) else { return nil }
            return String(data: name, encoding: .utf8)
        }
    }

    static func parsePairingReply(_ frame: Data) -> PairingReply {
        let fields = ProtoReader.parse(frame)
        return PairingReply(status: Int(fields.firstVarint(2) ?? 0), fields: fields)
    }

    /// Polo secret: SHA-256(clientModulus ‖ clientExponent ‖ serverModulus ‖
    /// serverExponent ‖ last 4 hex chars of the code). The first digest byte
    /// must equal the first byte of the 6-character code.
    static func computeSecret(code: String,
                              client: (modulus: Data, exponent: Data),
                              server: (modulus: Data, exponent: Data)) -> Data? {
        let normalized = code.uppercased().filter { $0.isHexDigit }
        guard normalized.count == 6,
              let codeBytes = Data(hexString: normalized), codeBytes.count == 3 else { return nil }
        var hasher = SHA256()
        hasher.update(data: client.modulus)
        hasher.update(data: client.exponent)
        hasher.update(data: server.modulus)
        hasher.update(data: server.exponent)
        hasher.update(data: codeBytes.suffix(2))
        let digest = Data(hasher.finalize())
        guard digest.first == codeBytes.first else { return nil }
        return digest
    }

    static func serverRSAParameters(peerCertificateDER: Data) throws -> (modulus: Data, exponent: Data) {
        guard let cert = SecCertificateCreateWithData(nil, peerCertificateDER as CFData),
              let key = SecCertificateCopyKey(cert) else {
            throw ConnectionError.failed("certificado da TV inválido")
        }
        return try IdentityManager.rsaParameters(from: key)
    }

    // MARK: Remote session (port 6466)

    static func remoteConfigure(features: Int) -> Data {
        var deviceInfo = ProtoWriter()
        deviceInfo.stringField(1, "iPhone")
        deviceInfo.stringField(2, "Apple")
        deviceInfo.varintField(3, 1)
        deviceInfo.stringField(4, "1")
        deviceInfo.stringField(5, "br.kd5remote")
        deviceInfo.stringField(6, "1.0.0")
        var body = ProtoWriter()
        body.varintField(1, UInt64(features))
        body.messageField(2, deviceInfo)
        var writer = ProtoWriter()
        writer.messageField(1, body)
        return writer.data
    }

    static func remoteSetActive(features: Int) -> Data {
        var body = ProtoWriter()
        body.varintField(1, UInt64(features))
        var writer = ProtoWriter()
        writer.messageField(2, body)
        return writer.data
    }

    static func remotePingResponse(value: UInt64) -> Data {
        var body = ProtoWriter()
        body.varintField(1, value)
        var writer = ProtoWriter()
        writer.messageField(9, body)
        return writer.data
    }

    enum Direction: UInt64 {
        case startLong = 1
        case endLong = 2
        case short = 3
    }

    static func remoteKeyInject(keyCode: Int, direction: Direction = .short) -> Data {
        var body = ProtoWriter()
        body.varintField(1, UInt64(keyCode))
        body.varintField(2, direction.rawValue)
        var writer = ProtoWriter()
        writer.messageField(10, body)
        return writer.data
    }

    static func remoteAppLink(_ link: String) -> Data {
        var body = ProtoWriter()
        body.stringField(1, link)
        var writer = ProtoWriter()
        writer.messageField(90, body)
        return writer.data
    }
}

extension Data {
    init?(hexString: String) {
        var data = Data()
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2, limitedBy: hexString.endIndex) ?? hexString.endIndex
            guard hexString.distance(from: index, to: next) == 2,
                  let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        self = data
    }
}

/// Android key codes (android.view.KeyEvent) carried by RemoteKeyInject.
enum RemoteKey: Int, CaseIterable {
    case home = 3
    case back = 4
    case dpadUp = 19
    case dpadDown = 20
    case dpadLeft = 21
    case dpadRight = 22
    case dpadCenter = 23
    case volumeUp = 24
    case volumeDown = 25
    case power = 26
    case enter = 66
    case del = 67
    case menu = 82
    case mediaPlayPause = 85
    case mediaStop = 86
    case mediaNext = 87
    case mediaPrevious = 88
    case mediaRewind = 89
    case mediaFastForward = 90
    case mute = 164
    case settings = 176
    case search = 84
    case tvInput = 178

    /// Key event sequence for typing one character, when supported.
    static func typingEvents(for character: Character) -> [(keyCode: Int, direction: ATVProtocol.Direction)]? {
        let shift = 59 // KEYCODE_SHIFT_LEFT
        if character.isLetter, let ascii = character.asciiValue {
            let lower = Character(UnicodeScalar(ascii | 0x20))
            guard let base = lower.asciiValue, base >= 97, base <= 122 else { return nil }
            let code = 29 + Int(base - 97) // KEYCODE_A..Z
            if character.isUppercase {
                return [(shift, .startLong), (code, .short), (shift, .endLong)]
            }
            return [(code, .short)]
        }
        if character.isNumber, let ascii = character.asciiValue, ascii >= 48, ascii <= 57 {
            return [(7 + Int(ascii - 48), .short)] // KEYCODE_0..9
        }
        switch character {
        case " ": return [(62, .short)]
        case "\n": return [(66, .short)]
        case ".": return [(56, .short)]
        case ",": return [(55, .short)]
        case "-": return [(69, .short)]
        case "/": return [(76, .short)]
        case "@": return [(77, .short)]
        case "_": return [(shift, .startLong), (69, .short), (shift, .endLong)]
        case ":": return [(shift, .startLong), (74, .short), (shift, .endLong)] // shift+semicolon
        default: return nil
        }
    }
}
