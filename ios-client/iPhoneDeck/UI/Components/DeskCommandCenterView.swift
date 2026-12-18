import SwiftUI

/// Center column Desk Command Center: Now Playing artwork + transport, CoreAudio volume/mic, and 4 quick Stream Deck shortcuts.
struct DeskCommandCenterView: View {
    @ObservedObject var viewModel: iPhoneDeckViewModel

    private var quickButtons: [DeckButton] {
        Array((viewModel.deckConfig.pages.first?.buttons ?? []).sorted { $0.slotIndex < $1.slotIndex }.prefix(4))
    }

    var body: some View {
        VStack(spacing: 10) {
            nowPlayingCard
            audioControlStrip
            quickShortcutsGrid
        }
    }

    private var nowPlayingCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Group {
                    if let uiImage = Base64ImageCache.image(forBase64: viewModel.mediaState.artworkBase64) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            Color.white.opacity(0.06)
                            Image(systemName: "music.note")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(viewModel.mediaState.track.isEmpty ? "Sin reproducción" : viewModel.mediaState.track)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(viewModel.mediaState.artist.isEmpty ? "Spotify / Apple Music" : viewModel.mediaState.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if viewModel.mediaState.durationMs > 0 {
                        let ratio = min(1.0, max(0.0, Double(viewModel.mediaState.progressMs) / Double(viewModel.mediaState.durationMs)))
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.12))
                                Capsule()
                                    .fill(OledTheme.accentGreen)
                                    .frame(width: bar.size.width * ratio)
                            }
                        }
                        .frame(height: 4)
                        .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                transportButton(symbol: "backward.fill") {
                    viewModel.sendMediaCommand(.previous)
                }
                transportButton(
                    symbol: viewModel.mediaState.isPlaying ? "pause.fill" : "play.fill",
                    accent: OledTheme.accentGreen,
                    prominent: true
                ) {
                    viewModel.sendMediaCommand(.playPause)
                }
                transportButton(symbol: "forward.fill") {
                    viewModel.sendMediaCommand(.next)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(OledTheme.cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(OledTheme.borderSubtle, lineWidth: 1))
        )
    }

    private var audioControlStrip: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.sendMediaCommand(.volDown)
            } label: {
                Image(systemName: "speaker.wave.1.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(OledTheme.cardElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

            Text("\(viewModel.metrics.outputVolume)%")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(OledTheme.accentCyan)
                .frame(minWidth: 44)

            Button {
                viewModel.sendMediaCommand(.volUp)
            } label: {
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(OledTheme.cardElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                viewModel.sendMediaCommand(.muteMic)
            } label: {
                let muted = viewModel.metrics.isMicMuted
                Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(muted ? OledTheme.accentRed : OledTheme.accentGreen)
                    .frame(width: 46, height: 38)
                    .background(
                        (muted ? OledTheme.accentRed : OledTheme.accentGreen).opacity(0.16),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(OledTheme.cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(OledTheme.borderSubtle, lineWidth: 1))
        )
    }

    private var quickShortcutsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(quickButtons) { btn in
                let accent = Color(hex: btn.accentColor)
                let flashing = viewModel.activeFlashingButtons.contains(btn.id)
                Button {
                    viewModel.executeDeckButton(btn)
                } label: {
                    HStack(spacing: 8) {
                        DeckButtonIconView(button: btn, size: 18)
                        Text(btn.label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(flashing ? accent.opacity(0.35) : OledTheme.cardSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(flashing ? accent : accent.opacity(0.35), lineWidth: 1)
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func transportButton(symbol: String, accent: Color = .white, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 17 : 15, weight: .bold))
                .foregroundStyle(prominent ? .black : accent)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(prominent ? accent : OledTheme.cardElevated)
                )
        }
        .buttonStyle(.plain)
    }
}

struct DeckButtonIconView: View {
    let button: DeckButton
    let size: CGFloat

    var body: some View {
        let accent = Color(hex: button.accentColor)
        switch button.iconType {
        case .appIcon:
            if let img = Base64ImageCache.image(forBase64: button.iconBase64) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size + 8, height: size + 8)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(systemName: "app.fill")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(accent)
            }
        case .sfSymbol:
            Image(systemName: button.iconName ?? "star.fill")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(accent)
        }
    }
}
