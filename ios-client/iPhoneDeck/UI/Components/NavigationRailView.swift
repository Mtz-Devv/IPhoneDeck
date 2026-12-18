import SwiftUI

struct NavigationRailView: View {
    @ObservedObject var viewModel: iPhoneDeckViewModel
    let isHorizontal: Bool

    var body: some View {
        Group {
            if isHorizontal {
                HStack(spacing: 12) {
                    statusButton
                    Spacer()
                    ForEach(DeckTab.allCases) { tab in
                        tabButton(tab)
                    }
                    Spacer()
                    nightModeButton
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(height: 56)
            } else {
                VStack(spacing: 12) {
                    statusButton
                    Spacer()
                    ForEach(DeckTab.allCases) { tab in
                        tabButton(tab)
                    }
                    Spacer()
                    nightModeButton
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 6)
                .frame(width: 58)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(OledTheme.cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(OledTheme.borderSubtle, lineWidth: 1)
                )
        )
    }

    private var statusButton: some View {
        Button {
            viewModel.showPairingSheet = true
        } label: {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.18))
                    .frame(width: 38, height: 38)
                Image(systemName: viewModel.isConnected ? "lock.shield.fill" : "wifi.exclamationmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(statusColor)
            }
        }
        .buttonStyle(.plain)
    }

    private func tabButton(_ tab: DeckTab) -> some View {
        let selected = viewModel.selectedTab == tab
        return Button {
            viewModel.selectedTab = tab
        } label: {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? OledTheme.accentBlue.opacity(0.22) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(selected ? OledTheme.accentBlue.opacity(0.7) : Color.clear, lineWidth: 1)
                    )
                    .frame(width: 44, height: 42)
                    .overlay(
                        Image(systemName: tab.symbolName)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(selected ? .white : .secondary)
                    )

                if tab == .mediaNotif && !viewModel.notifications.isEmpty {
                    Text("\(min(viewModel.notifications.count, 9))")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(OledTheme.accentRed, in: Circle())
                        .offset(x: 4, y: -4)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var nightModeButton: some View {
        Button {
            viewModel.toggleNightMode()
        } label: {
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(OledTheme.nightCrimson)
                .frame(width: 38, height: 38)
                .background(OledTheme.nightCrimson.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private var statusColor: Color {
        switch viewModel.connectionStatus {
        case .connected: return OledTheme.accentGreen
        case .connecting, .searching, .awaitingPin: return OledTheme.accentAmber
        case .disconnected, .securityError: return OledTheme.accentRed
        }
    }
}
