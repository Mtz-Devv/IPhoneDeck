import SwiftUI

struct PairingOverlayView: View {
    @ObservedObject var viewModel: iPhoneDeckViewModel

    @State private var pinInput: String = ""
    @State private var manualHost: String = ""
    @State private var manualPort: String = "8766"

    var body: some View {
        ZStack {
            Color.black.opacity(0.84)
                .ignoresSafeArea()
                .onTapGesture {
                    if viewModel.isConnected {
                        viewModel.showPairingSheet = false
                    }
                }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerRow

                    switch viewModel.connectionStatus {
                    case .securityError(let message):
                        securityErrorCard(message: message)
                    case .awaitingPin(let serverName, let err):
                        pinEntryCard(serverName: serverName, errorMessage: err)
                    default:
                        bonjourDiscoverySection
                        manualConnectionSection
                    }

                    settingsSection
                }
                .padding(20)
            }
            .frame(maxWidth: 480, maxHeight: 360)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(OledTheme.cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(OledTheme.borderAccent, lineWidth: 1)
                    )
            )
            .padding(16)
        }
        .onAppear {
            manualHost = viewModel.keychain.lastHost ?? ""
            manualPort = "\(viewModel.keychain.lastPort)"
        }
    }

    private var headerRow: some View {
        HStack {
            Image(systemName: "lock.shield.fill")
                .font(.title3)
                .foregroundStyle(OledTheme.accentBlue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Conexión cifrada iPhoneDeck")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Bonjour _iphonedeck._tcp · ECDH P-256 + AES-256-GCM")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                viewModel.showPairingSheet = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private func pinEntryCard(serverName: String, errorMessage: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Vincular con \(serverName)")
                .font(.subheadline.weight(.semibold))
            Text("Ingresa el PIN de 6 dígitos que aparece en la barra de menú de tu Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(OledTheme.accentRed)
            }

            HStack(spacing: 10) {
                TextField("000000", text: $pinInput)
                    .keyboardType(.numberPad)
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .background(OledTheme.cardElevated, in: RoundedRectangle(cornerRadius: 12))
                    .onChange(of: pinInput) { _, newValue in
                        let digits = newValue.filter { $0.isNumber }
                        if digits.count > 6 {
                            pinInput = String(digits.prefix(6))
                        } else if digits != newValue {
                            pinInput = digits
                        }
                    }

                Button("Vincular") {
                    viewModel.submitPIN(pinInput)
                    pinInput = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(pinInput.count != 6)
            }
        }
        .padding(12)
        .background(OledTheme.cardElevated.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
    }

    private func securityErrorCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Alerta de seguridad TOFU", systemImage: "exclamationmark.shield.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(OledTheme.accentRed)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(role: .destructive) {
                viewModel.trustNewServerAndReconnect()
            } label: {
                Text("Restablecer confianza y reconectar")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .background(OledTheme.accentRed.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private var bonjourDiscoverySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Macs detectadas en Wi-Fi")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if viewModel.discoveredServers.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text("Buscando _iphonedeck._tcp en tu red local...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OledTheme.cardElevated, in: RoundedRectangle(cornerRadius: 12))
            } else {
                ForEach(viewModel.discoveredServers) { server in
                    Button {
                        viewModel.connect(to: server)
                    } label: {
                        HStack {
                            Image(systemName: "laptopcomputer")
                                .foregroundStyle(OledTheme.accentBlue)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(server.hostDisplayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text(server.serviceName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(OledTheme.cardElevated, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var manualConnectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Conexión manual por IP")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField("192.168.1.50", text: $manualHost)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(8)
                    .background(OledTheme.cardElevated, in: RoundedRectangle(cornerRadius: 10))
                TextField("8766", text: $manualPort)
                    .keyboardType(.numberPad)
                    .frame(width: 68)
                    .padding(8)
                    .background(OledTheme.cardElevated, in: RoundedRectangle(cornerRadius: 10))
                Button("Conectar") {
                    viewModel.connectManual(host: manualHost, portString: manualPort)
                }
                .buttonStyle(.borderedProminent)
                .disabled(manualHost.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Toggle(isOn: Binding(
                get: { viewModel.autoNightScheduleEnabled },
                set: { viewModel.setAutoNightSchedule($0) }
            )) {
                Text("Modo Noche automático (22:00 – 07:00)")
                    .font(.caption)
            }
            Toggle("Protección OLED (Pixel-Shifting)", isOn: $viewModel.oledPixelShiftEnabled)
                .font(.caption)

            if viewModel.keychain.authToken != nil {
                Button(role: .destructive) {
                    viewModel.disconnectAndForgetPairing()
                } label: {
                    Label("Olvidar vinculación y rotar token", systemImage: "key.slash")
                        .font(.caption)
                }
                .padding(.top, 4)
            }
        }
    }
}
