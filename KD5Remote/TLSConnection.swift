import Foundation
import Network
import Security
import CryptoKit

enum ConnectionError: LocalizedError {
    case timeout
    case closed
    case failed(String)
    case certificateMismatch
    var errorDescription: String? {
        switch self {
        case .timeout: return "Tempo esgotado. Confira se o KD5 está ligado e no mesmo Wi-Fi."
        case .closed: return "A conexão com a TV foi encerrada."
        case .failed(let m): return "Falha de conexão: \(m)"
        case .certificateMismatch:
            return "O certificado da TV mudou desde o pareamento. Desconecte, apague o pareamento salvo e pareie de novo."
        }
    }
}

final class PeerCertificateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _der: Data?
    private var _mismatch = false
    var der: Data? { lock.lock(); defer { lock.unlock() }; return _der }
    var mismatch: Bool { lock.lock(); defer { lock.unlock() }; return _mismatch }
    func store(der: Data, mismatch: Bool) {
        lock.lock(); _der = der; _mismatch = mismatch; lock.unlock()
    }
    var fingerprint: String? {
        guard let der else { return nil }
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }
}

/// One mutual-TLS connection to the TV (pairing port 6467 or remote port 6466).
/// The TV presents a self-signed certificate, so normal chain validation is
/// replaced by: accept on first pairing, then pin the SHA-256 fingerprint.
final class TLSConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "br.kd5remote.tls")
    let peer = PeerCertificateBox()
    private var decoder = FrameDecoder()
    private var pendingFrames: [Data] = []
    private var frameWaiters: [(id: UUID, continuation: CheckedContinuation<Data, Error>)] = []
    private var terminalError: Error?
    private var started = false
    var onDisconnect: ((Error?) -> Void)?
    var onFrame: ((Data) -> Void)?

    init(host: String, port: UInt16, identity: SecIdentity, pinnedFingerprint: String?) {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        if let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(options, secIdentity)
        }
        let peerBox = peer
        sec_protocol_options_set_verify_block(options, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            var der: Data?
            if let certs = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
               let leaf = certs.first {
                der = SecCertificateCopyData(leaf) as Data
            }
            var mismatch = false
            if let der, let pinnedFingerprint {
                let fingerprint = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
                mismatch = fingerprint != pinnedFingerprint
            }
            if let der { peerBox.store(der: der, mismatch: mismatch) }
            complete(!mismatch && der != nil)
        }, queue)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.allowLocalEndpointReuse = true
        connection = NWConnection(host: NWEndpoint.Host(host),
                                  port: NWEndpoint.Port(rawValue: port)!,
                                  using: parameters)
    }

    func connect(timeout: TimeInterval = 10) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            let resumeOnce: (Result<Void, Error>) -> Void = { [weak self] result in
                guard let self else { return }
                self.queue.async {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(with: result)
                }
            }
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    resumeOnce(.success(()))
                    self.receiveLoop()
                case .failed(let error):
                    let mapped: Error = self.peer.mismatch ? ConnectionError.certificateMismatch
                        : ConnectionError.failed(error.localizedDescription)
                    resumeOnce(.failure(mapped))
                    self.finish(with: mapped)
                case .cancelled:
                    resumeOnce(.failure(ConnectionError.closed))
                    self.finish(with: nil)
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                // Runs on `queue`, same as resumeOnce's bookkeeping: only
                // cancel if the connection never became ready. Cancelling
                // unconditionally would kill pairing while the user types
                // the code, and drop the remote session after 10 s.
                guard let self, !resumed else { return }
                resumed = true
                continuation.resume(throwing: ConnectionError.timeout)
                self.connection.cancel()
            }
            if !started {
                started = true
                connection.start(queue: queue)
            }
        }
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let frames = self.decoder.append(data)
                for frame in frames { self.deliver(frame) }
            }
            if let error {
                self.finish(with: ConnectionError.failed(error.localizedDescription))
                return
            }
            if isComplete {
                self.finish(with: ConnectionError.closed)
                return
            }
            self.receiveLoop()
        }
    }

    private func deliver(_ frame: Data) {
        if let handler = onFrame {
            handler(frame)
            return
        }
        if !frameWaiters.isEmpty {
            frameWaiters.removeFirst().continuation.resume(returning: frame)
        } else {
            pendingFrames.append(frame)
        }
    }

    /// Used during pairing, where messages are request/response.
    func nextFrame(timeout: TimeInterval = 15) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if !self.pendingFrames.isEmpty {
                    continuation.resume(returning: self.pendingFrames.removeFirst())
                    return
                }
                if let terminalError = self.terminalError {
                    continuation.resume(throwing: terminalError)
                    return
                }
                let id = UUID()
                self.frameWaiters.append((id, continuation))
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    if let index = self.frameWaiters.firstIndex(where: { $0.id == id }) {
                        self.frameWaiters.remove(at: index)
                        continuation.resume(throwing: ConnectionError.timeout)
                    }
                }
            }
        }
    }

    func send(_ frame: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: ConnectionError.failed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func sendFramed(_ body: Data) async throws {
        try await send(ProtoWriter.framed(body))
    }

    private func finish(with error: Error?) {
        queue.async {
            guard self.terminalError == nil else { return }
            self.terminalError = error ?? ConnectionError.closed
            let waiters = self.frameWaiters
            self.frameWaiters.removeAll()
            for waiter in waiters { waiter.continuation.resume(throwing: self.terminalError!) }
            self.onDisconnect?(error)
        }
    }

    func cancel() {
        connection.cancel()
    }
}
