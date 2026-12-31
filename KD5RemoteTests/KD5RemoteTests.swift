import XCTest
import CryptoKit
@testable import KD5Remote

final class KD5RemoteTests: XCTestCase {
    func testKeyInjectEncoding() {
        // RemoteMessage { remote_key_inject { key_code: 19, direction: 3 } }
        let data = ATVProtocol.remoteKeyInject(keyCode: RemoteKey.dpadUp.rawValue)
        XCTAssertEqual([UInt8](data), [0x52, 0x04, 0x08, 0x13, 0x10, 0x03])
    }

    func testFraming() {
        let framed = ProtoWriter.framed(Data([0x01, 0x02, 0x03]))
        XCTAssertEqual([UInt8](framed), [0x03, 0x01, 0x02, 0x03])
        var decoder = FrameDecoder()
        XCTAssertEqual(decoder.append(Data([0x03, 0x01])), [])
        XCTAssertEqual(decoder.append(Data([0x02, 0x03])), [Data([0x01, 0x02, 0x03])])
    }

    func testPairingRequestFields() {
        let fields = ProtoReader.parse(ATVProtocol.pairingRequest(clientName: "KD5 Remote"))
        XCTAssertEqual(fields.firstVarint(1), 2)
        XCTAssertEqual(fields.firstVarint(2), 200)
        let body = ProtoReader.parse(fields.firstBytes(10)!)
        XCTAssertEqual(String(data: body.firstBytes(1)!, encoding: .utf8), "atvremote")
        XCTAssertEqual(String(data: body.firstBytes(2)!, encoding: .utf8), "KD5 Remote")
    }

    func testSecretChecksum() {
        let client = (modulus: Data(repeating: 0x11, count: 256), exponent: Data([0x01, 0x00, 0x01]))
        let server = (modulus: Data(repeating: 0x22, count: 256), exponent: Data([0x01, 0x00, 0x01]))
        var hasher = SHA256()
        hasher.update(data: client.modulus)
        hasher.update(data: client.exponent)
        hasher.update(data: server.modulus)
        hasher.update(data: server.exponent)
        hasher.update(data: Data([0x12, 0x34]))
        let digest = Data(hasher.finalize())
        let code = String(format: "%02X1234", digest[0])
        XCTAssertEqual(ATVProtocol.computeSecret(code: code, client: client, server: server), digest)
        let wrong = String(format: "%02X1234", digest[0] ^ 0xFF)
        XCTAssertNil(ATVProtocol.computeSecret(code: wrong, client: client, server: server))
        XCTAssertNil(ATVProtocol.computeSecret(code: "XYZ", client: client, server: server))
        XCTAssertNil(ATVProtocol.computeSecret(code: "12345", client: client, server: server))
    }

    func testTypingEvents() {
        XCTAssertEqual(RemoteKey.typingEvents(for: "a")?.first?.keyCode, 29)
        XCTAssertEqual(RemoteKey.typingEvents(for: "z")?.first?.keyCode, 54)
        XCTAssertEqual(RemoteKey.typingEvents(for: "0")?.first?.keyCode, 7)
        XCTAssertEqual(RemoteKey.typingEvents(for: " ")?.first?.keyCode, 62)
        XCTAssertNil(RemoteKey.typingEvents(for: "ã"))
        XCTAssertEqual(RemoteKey.typingEvents(for: "A")?.count, 3)
    }

    func testKeyCodes() {
        XCTAssertEqual(RemoteKey.home.rawValue, 3)
        XCTAssertEqual(RemoteKey.back.rawValue, 4)
        XCTAssertEqual(RemoteKey.dpadCenter.rawValue, 23)
        XCTAssertEqual(RemoteKey.power.rawValue, 26)
        XCTAssertEqual(RemoteKey.mute.rawValue, 164)
    }
}
