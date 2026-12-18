import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var coordinator: AgentCoordinator
    let onOpenDeckEditor: () -> Void
    let onQuit: () -> Void

    @State private var copiedPIN = false
    @State private var showPairedDevices = false

    private var formattedPIN: String {
        let pin = coordinator.pairingPIN
        guard pin.count == 6 else { return pin }
        return "\(pin.prefix(3)) \(pin.suffix(3))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.grid.3x2.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("iPhoneDeck Agent")
                            .font(.headline)
                        Text(coordinator.isServerRunning
                             ? "E2EE · \(coordinator.localIPAddress):\(coordinator.serverPort)"
                             : (coordinator.serverError ?? "Servidor detenido"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Circle()
                    .fill(coordinator.connectedClients.isEmpty ? (coordinator.isServerRunning ? Color.orange : Color.red) : Color.green)
                    .frame(width: 9, height: 9)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Estado del iPhone")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(coordinator.connectedClients.isEmpty ? "Esperando conexión" : "Cifrado activo")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(coordinator.connectedClients.isEmpty ? .orange : .green)
                }

                if coordinator.connectedClients.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi")
                            .foregroundStyle(.secondary)
                        Text("Abre iPhoneDeck en tu iPhone en la misma red Wi-Fi.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    ForEach(coordinator.connectedClients) { client in
                        HStack(spacing: 8) {
                            Image(systemName: "iphone.landscape")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(client.deviceName)
                                    .font(.subheadline.weight(.medium))
                                Text(client.endpointDescription)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "lock.shield.fill")
                                .foregroundStyle(.green)
                                .help("Sesión cifrada ECDH P-256 + AES-256-GCM")
                        }
                    }
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("PIN de Emparejamiento (6 dígitos)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                        let remaining = max(0, Int(coordinator.pinExpiresAt.timeIntervalSince(context.date)))
                        Text(remaining > 0 ? String(format: "%d:%02d", remaining / 60, remaining % 60) : "Expirado")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(remaining > 30 ? Color.secondary : Color.orange)
                    }
                }

                HStack(spacing: 10) {
                    Text(formattedPIN)
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .tracking(3)
                        .foregroundStyle(.primary)

                    Spacer()

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(coordinator.pairingPIN, forType: .string)
                        copiedPIN = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedPIN = false
                        }
                    } label: {
                        Image(systemName: copiedPIN ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .help("Copiar PIN")

                    Button {
                        coordinator.regeneratePIN()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .help("Renovar PIN por 5 minutos")
                }

                if !coordinator.serverFingerprint.isEmpty {
                    Text("Huella ECDSA: \(coordinator.serverFingerprint)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                if !coordinator.pairedDevices.isEmpty {
                    Divider()
                    DisclosureGroup(
                        isExpanded: $showPairedDevices,
                        content: {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(coordinator.pairedDevices) { device in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 0) {
                                            Text(device.deviceName)
                                                .font(.caption.weight(.medium))
                                            Text(device.pairedAt.formatted(date: .abbreviated, time: .shortened))
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button(role: .destructive) {
                                            coordinator.revokePairedDevice(id: device.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.caption)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Desvincular \(device.deviceName)")
                                    }
                                }

                                Button(role: .destructive) {
                                    coordinator.revokeAllPairedDevices()
                                } label: {
                                    Label("Revocar todos los dispositivos", systemImage: "key.slash")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.red)
                                .padding(.top, 2)
                            }
                            .padding(.top, 4)
                        },
                        label: {
                            Text("\(coordinator.pairedDevices.count) dispositivo(s) vinculado(s)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    )
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 10) {
                TelemetryMiniMetric(label: "CPU", value: String(format: "%.0f%%", coordinator.metrics.cpuPercent), color: .cyan)
                TelemetryMiniMetric(label: "RAM", value: String(format: "%.1f GB", coordinator.metrics.ramUsedGb), color: .green)
                TelemetryMiniMetric(label: "Temp", value: String(format: "%.0f°C", coordinator.metrics.tempCelsius), color: .orange)
                TelemetryMiniMetric(
                    label: "Mic",
                    value: coordinator.metrics.isMicMuted ? "MUTE" : "\(coordinator.metrics.outputVolume)%",
                    color: coordinator.metrics.isMicMuted ? .red : .blue
                )
            }
            .padding(.horizontal, 6)

            Toggle(
                isOn: Binding(
                    get: { coordinator.launchAtLoginEnabled },
                    set: { coordinator.setLaunchAtLogin($0) }
                )
            ) {
                Label("Iniciar automáticamente con macOS", systemImage: "power.circle")
                    .font(.caption)
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            if !coordinator.hasAccessibilityPermission {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text("Accesibilidad requerida para notificaciones.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Activar") {
                        coordinator.requestAccessibilityPermission()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                .padding(8)
                .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if let status = coordinator.lastActionStatus {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Divider()

            HStack {
                Button {
                    onOpenDeckEditor()
                } label: {
                    Label("Abrir Editor de Deck", systemImage: "square.grid.3x3.topleft.filled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    onQuit()
                } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help("Salir de iPhoneDeck Agent")
            }
        }
        .padding(16)
        .frame(width: 356)
    }
}

private struct TelemetryMiniMetric: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
