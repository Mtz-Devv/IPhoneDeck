import SwiftUI

struct RootView: View {
    @ObservedObject var viewModel: iPhoneDeckViewModel

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                OledTheme.background.ignoresSafeArea()

                if viewModel.isNightModeActive {
                    NightModeView(viewModel: viewModel)
                        .oledPixelShift(enabled: viewModel.oledPixelShiftEnabled)
                        .transition(.opacity)
                } else {
                    Group {
                        if isLandscape {
                            HStack(spacing: 10) {
                                NavigationRailView(viewModel: viewModel, isHorizontal: false)
                                contentView(isLandscape: true)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                        } else {
                            VStack(spacing: 10) {
                                contentView(isLandscape: false)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                NavigationRailView(viewModel: viewModel, isHorizontal: true)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                        }
                    }
                    .oledPixelShift(enabled: viewModel.oledPixelShiftEnabled)
                }

                if viewModel.showPairingSheet {
                    PairingOverlayView(viewModel: viewModel)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.22), value: viewModel.isNightModeActive)
            .animation(.easeInOut(duration: 0.2), value: viewModel.showPairingSheet)
        }
    }

    @ViewBuilder
    private func contentView(isLandscape: Bool) -> some View {
        switch viewModel.selectedTab {
        case .standBy:
            StandByDashboardView(viewModel: viewModel, isLandscape: isLandscape)
        case .streamDeck:
            StreamDeckView(viewModel: viewModel, isLandscape: isLandscape)
        case .mediaNotif:
            MediaNotifView(viewModel: viewModel, isLandscape: isLandscape)
        }
    }
}
