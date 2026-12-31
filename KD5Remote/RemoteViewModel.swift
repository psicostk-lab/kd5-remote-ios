import Foundation
import SwiftUI
import UIKit
import Combine

struct SavedDevice: Codable, Equatable {
    var name: String
    var host: String
    var fingerprint: String?
}

@MainActor
final class RemoteViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting
        case pairingWaitingCode
        case pairingVerifying
        case connected
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var deviceName: String = ""
    @Published var hostInput: String = ""
    @Published var pairingCode: String = ""
    @Published var volumeLevel: Int?
    @Published var volumeMax: Int?
    @Published var isMuted = false
    @Published var poweredOn: Bool?
    @Published var statusMessage: String = "Desconectado"

    let discovery = Discovery()

    private var pairingConnection: TLSConnection?
    private var remoteConnection: TLSConnection?
    private var negotiatedFeatures = ATVProtocol.requestedFeatures
    private var currentHost: String = ""
    private var currentName: String = ""
    private let savedKey = "savedDevice.v1"
    private var cancellables: Set<AnyCancellable> = []

    var savedDevice: SavedDevice? {
        guard let data = UserDefaults.standard.data(forKey: savedKey) else { return nil }
        return try? JSONDecoder().decode(SavedDevice.self, from: data)
    }

    var isConnected: Bool { phase == .connected }
    var isBusy: Bool {
        switch phase {
        case .connecting, .pairingVerifying: return true
        default: return false
        }
    }

    init() {
        discovery.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        if let saved = savedDevice {
            hostInput = saved.host
            deviceName = saved.name
            statusMessage = "Aparelho salvo: \(saved.name) (\(saved.host))"
        }
    }

    // MARK: - Pairing

    func startPairing(host: String, name: String) async {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            phase = .failed("Digite o IP do KD5 ou escolha um aparelho encontrado.")
            return
        }
        disconnect(silent: true)
        phase = .connecting
        statusMessage = "Conectando para parear…"
        currentHost = trimmed
        currentName = name.isEmpty ? "Mecool KD5" : name
        do {
            let identity = try IdentityManager.shared.identity()
            let connection = TLSConnection(host: trimmed, port: ATVProtocol.pairingPort,
                                           identity: identity, pinnedFingerprint: nil)
            pairingConnection = connection
            try await connection.connect(timeout: 10)

            try await connection.sendFramed(ATVProtocol.pairingRequest(clientName: "KD5 Remote"))
            let ack = ATVProtocol.parsePairingReply(try await connection.nextFrame())
            guard ack.status == 200, ack.fields.hasField(11) else {
                throw ConnectionError.failed("a TV recusou o pedido de pareamento (status \(ack.status))")
            }
            if let serverName = ack.serverName, !serverName.isEmpty {
                currentName = serverName
            }
            try await connection.sendFramed(ATVProtocol.pairingOptions())
            let options = ATVProtocol.parsePairingReply(try await connection.nextFrame())
            guard options.status == 200 else {
                throw ConnectionError.failed("a TV recusou as opções de pareamento (status \(options.status))")
            }
            try await connection.sendFramed(ATVProtocol.pairingConfiguration())
            let configAck = ATVProtocol.parsePairingReply(try await connection.nextFrame())
            guard configAck.status == 200, configAck.fields.hasField(31) else {
                throw ConnectionError.failed("a TV recusou a configuração de pareamento (status \(configAck.status))")
            }
            pairingCode = ""
            phase = .pairingWaitingCode
            statusMessage = "Digite o código de 6 caracteres mostrado na TV."
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            pairingConnection?.cancel()
            pairingConnection = nil
            phase = .failed(error.localizedDescription)
            statusMessage = "Pareamento não iniciado"
        }
    }

    func submitPairingCode() async {
        guard let connection = pairingConnection else {
            phase = .failed("A sessão de pareamento expirou. Tente parear de novo.")
            return
        }
        phase = .pairingVerifying
        do {
            guard let peerDER = connection.peer.der else {
                throw ConnectionError.failed("certificado da TV não recebido")
            }
            let client = try IdentityManager.shared.rsaParameters()
            let server = try ATVProtocol.serverRSAParameters(peerCertificateDER: peerDER)
            guard let secret = ATVProtocol.computeSecret(code: pairingCode, client: client, server: server) else {
                phase = .pairingWaitingCode
                statusMessage = "Código incorreto. Confira os 6 caracteres na TV e tente de novo."
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return
            }
            try await connection.sendFramed(ATVProtocol.pairingSecret(secret))
            let ack = ATVProtocol.parsePairingReply(try await connection.nextFrame(timeout: 15))
            guard ack.status == 200, ack.fields.hasField(41) else {
                throw ConnectionError.failed("a TV recusou o código (status \(ack.status)). Pareie de novo.")
            }
            let saved = SavedDevice(name: currentName, host: currentHost,
                                    fingerprint: connection.peer.fingerprint)
            if let data = try? JSONEncoder().encode(saved) {
                UserDefaults.standard.set(data, forKey: savedKey)
            }
            connection.cancel()
            pairingConnection = nil
            statusMessage = "Pareado! Conectando…"
            await connect(host: saved.host, name: saved.name)
        } catch {
            connection.cancel()
            pairingConnection = nil
            phase = .failed(error.localizedDescription)
            statusMessage = "Pareamento falhou"
        }
    }

    func cancelPairing() {
        pairingConnection?.cancel()
        pairingConnection = nil
        phase = .idle
        statusMessage = "Pareamento cancelado"
    }

    // MARK: - Remote session

    func connectSaved() async {
        guard let saved = savedDevice else {
            phase = .failed("Nenhum aparelho salvo. Pareie primeiro.")
            return
        }
        await connect(host: saved.host, name: saved.name)
    }

    func connect(host: String, name: String) async {
        disconnect(silent: true)
        phase = .connecting
        statusMessage = "Conectando a \(name)…"
        currentHost = host
        currentName = name
        deviceName = name
        do {
            let identity = try IdentityManager.shared.identity()
            let pinned = (savedDevice?.host == host) ? savedDevice?.fingerprint : nil
            let connection = TLSConnection(host: host, port: ATVProtocol.remotePort,
                                           identity: identity, pinnedFingerprint: pinned)
            remoteConnection = connection
            connection.onFrame = { [weak self] frame in
                Task { @MainActor in self?.handleRemoteFrame(frame) }
            }
            connection.onDisconnect = { [weak self] error in
                Task { @MainActor in
                    guard let self, self.remoteConnection === connection else { return }
                    if self.phase == .connected || self.phase == .connecting {
                        self.phase = .idle
                        self.statusMessage = error?.localizedDescription ?? "Desconectado"
                    }
                    self.remoteConnection = nil
                }
            }
            try await connection.connect(timeout: 10)
            // The TV speaks first with RemoteConfigure; handleRemoteFrame
            // replies and completes the handshake. Give it a moment.
            for _ in 0..<50 {
                if phase == .connected { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if phase == .connecting, remoteConnection === connection {
                // Some firmwares accept keys after configure even without a
                // start message; treat a live TLS session as usable.
                phase = .connected
                statusMessage = "Conectado a \(name)"
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            remoteConnection?.cancel()
            remoteConnection = nil
            phase = .failed(error.localizedDescription)
            statusMessage = "Não conectou. Se nunca pareou, toque em Parear."
        }
    }

    private func handleRemoteFrame(_ frame: Data) {
        let fields = ProtoReader.parse(frame)
        if let configure = fields.firstBytes(1) {
            let inner = ProtoReader.parse(configure)
            let tvFeatures = Int(inner.firstVarint(1) ?? 0)
            negotiatedFeatures = tvFeatures == 0 ? ATVProtocol.requestedFeatures
                : (tvFeatures & ATVProtocol.requestedFeatures)
            if negotiatedFeatures == 0 { negotiatedFeatures = ATVProtocol.featureKey }
            Task { try? await remoteConnection?.sendFramed(ATVProtocol.remoteConfigure(features: negotiatedFeatures)) }
        }
        if fields.hasField(2) { // RemoteSetActive from TV
            Task {
                try? await remoteConnection?.sendFramed(ATVProtocol.remoteSetActive(features: negotiatedFeatures))
                await MainActor.run {
                    if self.phase == .connecting {
                        self.phase = .connected
                        self.statusMessage = "Conectado a \(self.currentName)"
                    }
                }
            }
        }
        if let ping = fields.firstBytes(8) {
            let inner = ProtoReader.parse(ping)
            let value = inner.firstVarint(1) ?? 0
            Task { try? await remoteConnection?.sendFramed(ATVProtocol.remotePingResponse(value: value)) }
        }
        if let start = fields.firstBytes(40) {
            let inner = ProtoReader.parse(start)
            poweredOn = (inner.firstVarint(1) ?? 0) != 0
            if phase == .connecting {
                phase = .connected
                statusMessage = "Conectado a \(currentName)"
            }
        }
        if let volume = fields.firstBytes(50) {
            let inner = ProtoReader.parse(volume)
            volumeMax = inner.firstVarint(6).map(Int.init)
            volumeLevel = inner.firstVarint(7).map(Int.init)
            isMuted = (inner.firstVarint(8) ?? 0) != 0
        }
    }

    func disconnect(silent: Bool = false) {
        remoteConnection?.cancel()
        remoteConnection = nil
        pairingConnection?.cancel()
        pairingConnection = nil
        if !silent {
            phase = .idle
            statusMessage = "Desconectado"
        }
    }

    func forgetSavedDevice() {
        disconnect()
        UserDefaults.standard.removeObject(forKey: savedKey)
        phase = .idle
        statusMessage = "Pareamento salvo apagado. Pareie de novo para usar."
    }

    // MARK: - Commands

    func send(_ key: RemoteKey) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let connection = remoteConnection, phase == .connected else { return }
        Task {
            do {
                try await connection.sendFramed(ATVProtocol.remoteKeyInject(keyCode: key.rawValue))
            } catch {
                await MainActor.run {
                    self.phase = .failed(error.localizedDescription)
                    self.statusMessage = "Comando não enviado"
                }
            }
        }
    }

    func sendLongPress(_ key: RemoteKey) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guard let connection = remoteConnection, phase == .connected else { return }
        Task {
            try? await connection.sendFramed(ATVProtocol.remoteKeyInject(keyCode: key.rawValue, direction: .startLong))
            try? await Task.sleep(nanoseconds: 600_000_000)
            try? await connection.sendFramed(ATVProtocol.remoteKeyInject(keyCode: key.rawValue, direction: .endLong))
        }
    }

    func launchApp(packageID: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let connection = remoteConnection, phase == .connected else { return }
        Task {
            try? await connection.sendFramed(ATVProtocol.remoteAppLink("market://launch?id=\(packageID)"))
        }
    }

    /// Types text as key events. Supports letters, digits and basic symbols;
    /// accented characters are skipped and reported.
    func sendText(_ text: String) {
        guard let connection = remoteConnection, phase == .connected else { return }
        var skipped = 0
        var events: [(Int, ATVProtocol.Direction)] = []
        for character in text {
            if let sequence = RemoteKey.typingEvents(for: character) {
                events.append(contentsOf: sequence)
            } else {
                skipped += 1
            }
        }
        Task {
            for (code, direction) in events {
                try? await connection.sendFramed(ATVProtocol.remoteKeyInject(keyCode: code, direction: direction))
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            if skipped > 0 {
                await MainActor.run {
                    self.statusMessage = "\(skipped) caractere(s) não suportado(s) foram ignorados (acentos, por exemplo)."
                }
            }
        }
    }
}
