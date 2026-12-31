import Foundation
import Security
import CryptoKit

enum IdentityError: LocalizedError {
    case keyGeneration(String)
    case certificateCreation(String)
    case keychain(String)
    case identityNotFound
    var errorDescription: String? {
        switch self {
        case .keyGeneration(let m): return "Falha ao gerar a chave do aparelho: \(m)"
        case .certificateCreation(let m): return "Falha ao criar o certificado: \(m)"
        case .keychain(let m): return "Falha no Keychain: \(m)"
        case .identityNotFound: return "Identidade de pareamento não encontrada no Keychain."
        }
    }
}

/// Creates and persists a per-installation RSA-2048 identity (private key +
/// self-signed X.509 certificate) in the iOS Keychain. The Android TV pins
/// this certificate during pairing, so it must survive app relaunches.
/// No shared/embedded certificate is used.
final class IdentityManager {
    static let shared = IdentityManager()
    private let keyTag = Data("br.kd5remote.client-key.v1".utf8)
    private let certLabel = "KD5 Remote Client"
    private var cachedIdentity: SecIdentity?
    private var cachedCertificate: SecCertificate?
    private let lock = NSLock()

    func identity() throws -> SecIdentity {
        lock.lock(); defer { lock.unlock() }
        if let cachedIdentity { return cachedIdentity }
        if let existing = try? loadIdentity() {
            cachedIdentity = existing
            return existing
        }
        let identity = try createIdentity()
        cachedIdentity = identity
        return identity
    }

    func certificate() throws -> SecCertificate {
        let identity = try identity()
        var cert: SecCertificate?
        let status = SecIdentityCopyCertificate(identity, &cert)
        guard status == errSecSuccess, let cert else {
            throw IdentityError.certificateCreation("SecIdentityCopyCertificate: \(status)")
        }
        return cert
    }

    /// RSA modulus/exponent of our own certificate, for the pairing secret.
    func rsaParameters() throws -> (modulus: Data, exponent: Data) {
        let cert = try certificate()
        guard let key = SecCertificateCopyKey(cert) else {
            throw IdentityError.certificateCreation("chave pública ausente")
        }
        return try Self.rsaParameters(from: key)
    }

    static func rsaParameters(from publicKey: SecKey) throws -> (modulus: Data, exponent: Data) {
        var error: Unmanaged<CFError>?
        guard let der = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw IdentityError.certificateCreation("exportação da chave pública falhou")
        }
        // PKCS#1 RSAPublicKey ::= SEQUENCE { modulus INTEGER, exponent INTEGER }
        var reader = ASN1Reader(data: der)
        guard let sequence = reader.readTLV(), sequence.tag == 0x30 else {
            throw IdentityError.certificateCreation("chave pública inválida")
        }
        var inner = ASN1Reader(data: sequence.value)
        guard let mod = inner.readTLV(), mod.tag == 0x02,
              let exp = inner.readTLV(), exp.tag == 0x02 else {
            throw IdentityError.certificateCreation("chave pública inválida")
        }
        return (stripLeadingZeros(mod.value), exponentBytes(exp.value))
    }

    private static func stripLeadingZeros(_ data: Data) -> Data {
        var d = data
        while d.count > 1, d.first == 0 { d.removeFirst() }
        return d
    }

    /// The reference pairing implementation formats the exponent as hex with a
    /// leading zero nibble (65537 -> 01 00 01). Replicate that exactly so the
    /// TV's checksum verification matches.
    private static func exponentBytes(_ data: Data) -> Data {
        let stripped = stripLeadingZeros(data)
        let hex = stripped.map { String(format: "%02x", $0) }.joined()
        let trimmed = String(hex.drop(while: { $0 == "0" }))
        let padded = "0" + (trimmed.isEmpty ? "0" : trimmed)
        var out = Data()
        var idx = padded.startIndex
        while idx < padded.endIndex {
            let next = padded.index(idx, offsetBy: 2, limitedBy: padded.endIndex) ?? padded.endIndex
            if let byte = UInt8(padded[idx..<next], radix: 16) { out.append(byte) }
            idx = next
        }
        return out
    }

    // MARK: - Keychain

    private func loadIdentity() throws -> SecIdentity {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let identities = result as? [SecIdentity] else {
            throw IdentityError.identityNotFound
        }
        for identity in identities {
            var cert: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert else { continue }
            if (SecCertificateCopySubjectSummary(cert) as String?)?.hasPrefix(certLabel) == true {
                cachedCertificate = cert
                return identity
            }
        }
        throw IdentityError.identityNotFound
    }

    private func createIdentity() throws -> SecIdentity {
        // Remove leftovers from a previous partial creation.
        SecItemDelete([kSecClass as String: kSecClassKey,
                       kSecAttrApplicationTag as String: keyTag] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassCertificate,
                       kSecAttrLabel as String: certLabel] as CFDictionary)

        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: keyTag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw IdentityError.keyGeneration(error?.takeRetainedValue().localizedDescription ?? "desconhecido")
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw IdentityError.keyGeneration("chave pública ausente")
        }
        let certDER = try Self.makeSelfSignedCertificate(privateKey: privateKey, publicKey: publicKey, commonName: certLabel)
        guard let certificate = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw IdentityError.certificateCreation("DER rejeitado pelo iOS")
        }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: certLabel
            // No kSecAttrAccessible here: that attribute applies to keys and
            // passwords, not certificate items, and can make SecItemAdd fail
            // with errSecParam. The private key keeps its accessibility.
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
            throw IdentityError.keychain("SecItemAdd certificado: \(status)")
        }
        cachedCertificate = certificate
        return try loadIdentity()
    }

    func resetIdentity() {
        lock.lock(); defer { lock.unlock() }
        cachedIdentity = nil
        cachedCertificate = nil
        SecItemDelete([kSecClass as String: kSecClassKey,
                       kSecAttrApplicationTag as String: keyTag] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassCertificate,
                       kSecAttrLabel as String: certLabel] as CFDictionary)
    }

    // MARK: - X.509 self-signed certificate (manual ASN.1 DER)

    private static func makeSelfSignedCertificate(privateKey: SecKey, publicKey: SecKey, commonName: String) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let pkcs1 = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw IdentityError.certificateCreation("exportação da chave pública falhou")
        }
        let sha256WithRSA = ASN1.sequence([ASN1.oid([1, 2, 840, 113549, 1, 1, 11]), ASN1.null])
        let name = ASN1.sequence([
            ASN1.set([ASN1.sequence([ASN1.oid([2, 5, 4, 3]), ASN1.utf8(commonName + " " + String(UUID().uuidString.prefix(8)))])])
        ])
        let now = Date()
        let notBefore = now.addingTimeInterval(-86_400)
        let notAfter = now.addingTimeInterval(10 * 365 * 86_400)
        let validity = ASN1.sequence([ASN1.utcTime(notBefore), ASN1.utcTime(notAfter)])
        let spki = ASN1.sequence([
            ASN1.sequence([ASN1.oid([1, 2, 840, 113549, 1, 1, 1]), ASN1.null]),
            ASN1.bitString(pkcs1)
        ])
        // Extensions: basicConstraints CA:TRUE (required by the TV service),
        // keyUsage, extKeyUsage clientAuth+serverAuth, subjectAltName.
        let basicConstraints = ASN1.sequence([
            ASN1.oid([2, 5, 29, 19]), ASN1.boolean(true),
            ASN1.octetString(ASN1.sequence([ASN1.boolean(true)]))
        ])
        let keyUsage = ASN1.sequence([
            ASN1.oid([2, 5, 29, 15]), ASN1.boolean(true),
            ASN1.octetString(ASN1.bitString(Data([0b1010_0100]), unusedBits: 2))
        ])
        let extKeyUsage = ASN1.sequence([
            ASN1.oid([2, 5, 29, 37]),
            ASN1.octetString(ASN1.sequence([ASN1.oid([1, 3, 6, 1, 5, 5, 7, 3, 2]),
                                            ASN1.oid([1, 3, 6, 1, 5, 5, 7, 3, 1])]))
        ])
        let san = ASN1.sequence([
            ASN1.oid([2, 5, 29, 17]),
            ASN1.octetString(ASN1.sequence([ASN1.contextPrimitive(2, Data("kd5-remote.local".utf8))]))
        ])
        let extensions = ASN1.contextConstructed(3, ASN1.sequence([basicConstraints, keyUsage, extKeyUsage, san]))
        var serial = Data((0..<8).map { _ in UInt8.random(in: 0...255) })
        serial[0] &= 0x7F
        if serial.allSatisfy({ $0 == 0 }) { serial[7] = 1 }
        let tbs = ASN1.sequence([
            ASN1.contextConstructed(0, ASN1.integer(Data([2]))), // v3
            ASN1.integer(serial),
            sha256WithRSA,
            name,
            validity,
            name,
            spki,
            extensions
        ])
        guard let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, tbs as CFData, &error) as Data? else {
            throw IdentityError.certificateCreation(error?.takeRetainedValue().localizedDescription ?? "assinatura falhou")
        }
        return ASN1.sequence([tbs, sha256WithRSA, ASN1.bitString(signature)])
    }
}

enum ASN1 {
    static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var v = count
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
    static func tlv(_ tag: UInt8, _ value: Data) -> Data {
        var out = Data([tag]); out.append(length(value.count)); out.append(value); return out
    }
    static func sequence(_ parts: [Data]) -> Data { tlv(0x30, parts.reduce(Data(), +)) }
    static func set(_ parts: [Data]) -> Data { tlv(0x31, parts.reduce(Data(), +)) }
    static func integer(_ value: Data) -> Data {
        // Work on an array: Data indices shift after removeFirst(), so
        // subscripting v[1] on a sliced Data reads the wrong byte (or traps).
        var v = [UInt8](value)
        while v.count > 1, v[0] == 0, (v[1] & 0x80) == 0 { v.removeFirst() }
        if let first = v.first, first & 0x80 != 0 { v.insert(0, at: 0) }
        return tlv(0x02, Data(v))
    }
    static func boolean(_ value: Bool) -> Data { tlv(0x01, Data([value ? 0xFF : 0x00])) }
    static var null: Data { Data([0x05, 0x00]) }
    static func utf8(_ string: String) -> Data { tlv(0x0C, Data(string.utf8)) }
    static func octetString(_ value: Data) -> Data { tlv(0x04, value) }
    static func bitString(_ value: Data, unusedBits: UInt8 = 0) -> Data {
        tlv(0x03, Data([unusedBits]) + value)
    }
    static func contextConstructed(_ tag: UInt8, _ value: Data) -> Data { tlv(0xA0 | tag, value) }
    static func contextPrimitive(_ tag: UInt8, _ value: Data) -> Data { tlv(0x80 | tag, value) }
    static func oid(_ arcs: [Int]) -> Data {
        var bytes: [UInt8] = [UInt8(arcs[0] * 40 + arcs[1])]
        for arc in arcs.dropFirst(2) {
            var stack: [UInt8] = [UInt8(arc & 0x7F)]
            var v = arc >> 7
            while v > 0 { stack.insert(UInt8(v & 0x7F) | 0x80, at: 0); v >>= 7 }
            bytes.append(contentsOf: stack)
        }
        return tlv(0x06, Data(bytes))
    }
    static func utcTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return tlv(0x17, Data(formatter.string(from: date).utf8))
    }
}

struct ASN1Reader {
    let data: Data
    var offset = 0
    mutating func readTLV() -> (tag: UInt8, value: Data)? {
        guard offset < data.count else { return nil }
        let tag = data[data.startIndex + offset]; offset += 1
        guard offset < data.count else { return nil }
        var length = Int(data[data.startIndex + offset]); offset += 1
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard count > 0, count <= 4, offset + count <= data.count else { return nil }
            length = 0
            for _ in 0..<count {
                length = (length << 8) | Int(data[data.startIndex + offset]); offset += 1
            }
        }
        guard offset + length <= data.count else { return nil }
        let start = data.startIndex + offset
        let value = Data(data[start..<start + length])
        offset += length
        return (tag, value)
    }
}
