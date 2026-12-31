import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var vm: RemoteViewModel
    @State private var manualName = "Mecool KD5"
    @State private var textToSend = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    statusCard
                    if vm.phase == .pairingWaitingCode || vm.phase == .pairingVerifying {
                        pairingCard
                    } else if vm.isConnected {
                        remotePad
                    } else {
                        connectionCard
                    }
                }
                .padding()
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("KD5 Remote")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - Status

    private var statusCard: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(vm.isConnected ? Color.green : (vm.isBusy ? Color.yellow : Color.gray))
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.deviceName.isEmpty ? "Mecool KD5" : vm.deviceName)
                    .font(.headline)
                Text(vm.statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let level = vm.volumeLevel, let max = vm.volumeMax, max > 0 {
                    Text("Volume: \(level)/\(max)\(vm.isMuted ? " (mudo)" : "")")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if vm.isBusy { ProgressView() }
        }
        .padding()
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Connection / discovery

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if case .failed(let message) = vm.phase {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            if let saved = vm.savedDevice {
                Button {
                    Task { await vm.connectSaved() }
                } label: {
                    Label("Conectar a \(saved.name)", systemImage: "play.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.isBusy)
            }

            HStack {
                Text("Aparelhos na rede").font(.headline)
                Spacer()
                Button(vm.discovery.isSearching ? "Procurando…" : "Procurar") {
                    vm.discovery.start()
                }
                .disabled(vm.discovery.isSearching)
            }

            if vm.discovery.devices.isEmpty {
                Text("Nenhum aparelho encontrado ainda. Ligue o KD5, deixe o iPhone no mesmo Wi-Fi e toque em Procurar. Se não aparecer, digite o IP manualmente abaixo.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(vm.discovery.devices) { device in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(device.name)
                            Text(device.host).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Parear") {
                            Task { await vm.startPairing(host: device.host, name: device.name) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(vm.isBusy)
                    }
                    .padding(.vertical, 4)
                }
            }

            Divider()

            Text("Parear pelo IP").font(.headline)
            TextField("IP do KD5 (ex.: 192.168.0.50)", text: $vm.hostInput)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            Text("O IP fica em Configurações da TV > Rede, ou na lista de aparelhos do roteador.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                Task { await vm.startPairing(host: vm.hostInput, name: manualName) }
            } label: {
                Label("Parear com a TV", systemImage: "link")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.isBusy || vm.hostInput.trimmingCharacters(in: .whitespaces).isEmpty)

            if vm.savedDevice != nil {
                Button("Apagar pareamento salvo", role: .destructive) {
                    vm.forgetSavedDevice()
                }
                .font(.footnote)
            }
        }
        .padding()
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
        .onAppear { vm.discovery.start() }
    }

    // MARK: - Pairing code

    private var pairingCard: some View {
        VStack(spacing: 16) {
            Image(systemName: "tv")
                .font(.system(size: 44))
                .foregroundStyle(.green)
            Text("Código na TV")
                .font(.title3.bold())
            Text("Digite os 6 caracteres que apareceram na tela do KD5. Letras de A a F e números.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            TextField("ABC123", text: $vm.pairingCode)
                .font(.system(size: 32, weight: .bold, design: .monospaced))
                .multilineTextAlignment(.center)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .focused($codeFocused)
                .padding(12)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .onChange(of: vm.pairingCode) { newValue in
                    vm.pairingCode = String(newValue.uppercased().filter { $0.isHexDigit }.prefix(6))
                }
            Button {
                Task { await vm.submitPairingCode() }
            } label: {
                Label("Confirmar código", systemImage: "checkmark.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.pairingCode.count != 6 || vm.phase == .pairingVerifying)
            Button("Cancelar", role: .destructive) { vm.cancelPairing() }
        }
        .padding()
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
        .onAppear { codeFocused = true }
    }

    // MARK: - Remote pad

    private var remotePad: some View {
        VStack(spacing: 18) {
            HStack {
                remoteButton("power", key: .power, tint: .red)
                Spacer()
                remoteButton("gearshape.fill", key: .settings)
                remoteButton("magnifyingglass", key: .search)
                Button {
                    vm.disconnect()
                } label: {
                    Image(systemName: "wifi.slash")
                        .frame(width: 52, height: 52)
                        .background(Color.white.opacity(0.1), in: Circle())
                }
                .accessibilityLabel("Desconectar")
            }

            // D-pad
            VStack(spacing: 10) {
                remoteButton("chevron.up", key: .dpadUp, size: 68)
                HStack(spacing: 10) {
                    remoteButton("chevron.left", key: .dpadLeft, size: 68)
                    Button {
                        vm.send(.dpadCenter)
                    } label: {
                        Text("OK")
                            .font(.title3.bold())
                            .frame(width: 84, height: 84)
                            .background(Color.green.opacity(0.85), in: Circle())
                            .foregroundStyle(.black)
                    }
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in
                        vm.sendLongPress(.dpadCenter)
                    })
                    remoteButton("chevron.right", key: .dpadRight, size: 68)
                }
                remoteButton("chevron.down", key: .dpadDown, size: 68)
            }

            HStack(spacing: 12) {
                labeledButton("arrow.uturn.backward", "Voltar", key: .back)
                labeledButton("house.fill", "Início", key: .home)
                labeledButton("line.3.horizontal", "Menu", key: .menu)
            }

            HStack(spacing: 12) {
                labeledButton("speaker.wave.1.fill", "Vol −", key: .volumeDown)
                labeledButton("speaker.slash.fill", "Mudo", key: .mute)
                labeledButton("speaker.wave.3.fill", "Vol +", key: .volumeUp)
            }

            HStack(spacing: 12) {
                remoteButton("backward.fill", key: .mediaRewind)
                remoteButton("backward.end.fill", key: .mediaPrevious)
                remoteButton("playpause.fill", key: .mediaPlayPause, size: 64, tint: .green)
                remoteButton("forward.end.fill", key: .mediaNext)
                remoteButton("forward.fill", key: .mediaFastForward)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Abrir app").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                    appButton("YouTube", packageID: "com.google.android.youtube.tv")
                    appButton("Netflix", packageID: "com.netflix.ninja")
                    appButton("Prime Video", packageID: "com.amazon.amazonvideo.livingroom")
                    appButton("Disney+", packageID: "com.disney.disneyplus")
                    appButton("Spotify", packageID: "com.spotify.tv.android")
                    appButton("Globoplay", packageID: "com.globo.globotv")
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Enviar texto").font(.headline)
                HStack {
                    TextField("Texto para digitar na TV", text: $textToSend)
                        .padding(10)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    Button("Enviar") {
                        vm.sendText(textToSend)
                        textToSend = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(textToSend.isEmpty)
                }
                HStack {
                    Button {
                        vm.send(.del)
                    } label: {
                        Label("Apagar", systemImage: "delete.left")
                    }
                    .buttonStyle(.bordered)
                    Button {
                        vm.send(.enter)
                    } label: {
                        Label("Enter", systemImage: "return")
                    }
                    .buttonStyle(.bordered)
                }
                Text("Funciona melhor em campos de busca. Acentos podem ser ignorados.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
    }

    private func remoteButton(_ systemImage: String, key: RemoteKey, size: CGFloat = 56, tint: Color = .white) -> some View {
        Button {
            vm.send(key)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(Color.white.opacity(0.1), in: Circle())
        }
    }

    private func labeledButton(_ systemImage: String, _ title: String, key: RemoteKey) -> some View {
        Button {
            vm.send(key)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
        }
        .foregroundStyle(.white)
    }

    private func appButton(_ title: String, packageID: String) -> some View {
        Button(title) { vm.launchApp(packageID: packageID) }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity)
    }
}
