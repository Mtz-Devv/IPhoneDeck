import SwiftUI

struct StreamDeckView: View {
    @ObservedObject var viewModel: iPhoneDeckViewModel
    let isLandscape: Bool

    @State private var selectedPageIndex: Int = 0

    private var pages: [DeckPage] {
        viewModel.deckConfig.pages
    }

    private var currentPage: DeckPage? {
        guard !pages.isEmpty else { return nil }
        let safeIdx = min(max(0, selectedPageIndex), pages.count - 1)
        return pages[safeIdx]
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pages.enumerated()), id: \.element.id) { idx, page in
                            let selected = idx == min(selectedPageIndex, max(0, pages.count - 1))
                            Button {
                                selectedPageIndex = idx
                            } label: {
                                Text(page.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(selected ? .black : .white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(selected ? OledTheme.accentBlue : OledTheme.cardSurface)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Spacer()

                if let err = viewModel.errorBannerMessage {
                    Text(err)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(OledTheme.accentRed, in: Capsule())
                        .lineLimit(1)
                }
            }

            if let page = currentPage {
                let colCount = isLandscape ? 5 : 3
                let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: colCount)

                GeometryReader { geo in
                    let rowCount: CGFloat = isLandscape ? 3 : 5
                    let totalSpacing = 10 * (rowCount - 1)
                    let cellHeight = max(56, (geo.size.height - totalSpacing) / rowCount)

                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(0..<15, id: \.self) { slotIndex in
                            if let btn = page.button(at: slotIndex) {
                                deckButtonTile(btn, height: cellHeight)
                            } else {
                                emptySlotTile(height: cellHeight)
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "square.grid.3x3")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Conecta con tu Mac para sincronizar tu Stream Deck 5×3.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func deckButtonTile(_ button: DeckButton, height: CGFloat) -> some View {
        let accent = Color(hex: button.accentColor)
        let flashing = viewModel.activeFlashingButtons.contains(button.id)

        return Button {
            viewModel.executeDeckButton(button)
        } label: {
            VStack(spacing: 6) {
                DeckButtonIconView(button: button, size: isLandscape ? 24 : 26)
                Text(button.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 4)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(flashing ? accent.opacity(0.35) : OledTheme.cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(flashing ? .white : accent.opacity(0.65), lineWidth: flashing ? 2 : 1.2)
                    )
            )
            .scaleEffect(flashing ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.14), value: flashing)
        }
        .buttonStyle(.plain)
    }

    private func emptySlotTile(height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(OledTheme.cardSurface.opacity(0.35))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(OledTheme.borderSubtle, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            )
            .frame(height: height)
    }
}
