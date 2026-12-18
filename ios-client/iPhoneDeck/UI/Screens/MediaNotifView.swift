import SwiftUI

struct MediaNotifView: View {
    @ObservedObject var viewModel: iPhoneDeckViewModel
    let isLandscape: Bool

    var body: some View {
        if isLandscape {
            HStack(spacing: 12) {
                DeskCommandCenterView(viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                notificationsPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(spacing: 12) {
                DeskCommandCenterView(viewModel: viewModel)
                notificationsPanel
                    .frame(maxHeight: .infinity)
            }
        }
    }

    private var notificationsPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Notificaciones Mac", systemImage: "bell.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                if !viewModel.notifications.isEmpty {
                    Button {
                        viewModel.dismissAllNotifications()
                    } label: {
                        Text("Borrar todo")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(OledTheme.accentRed)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(OledTheme.accentRed.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if viewModel.notifications.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Sin notificaciones pendientes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(viewModel.notifications) { notif in
                            HStack(alignment: .top, spacing: 10) {
                                if let img = Base64ImageCache.image(forBase64: notif.appIconBase64) {
                                    Image(uiImage: img)
                                        .resizable()
                                        .frame(width: 30, height: 30)
                                        .clipShape(RoundedRectangle(cornerRadius: 7))
                                } else {
                                    Image(systemName: "app.badge.fill")
                                        .font(.title3)
                                        .foregroundStyle(OledTheme.accentBlue)
                                        .frame(width: 30, height: 30)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(notif.appName)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(OledTheme.accentCyan)
                                    Text(notif.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    if !notif.body.isEmpty {
                                        Text(notif.body)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }

                                Spacer()

                                Button {
                                    viewModel.dismissNotification(id: notif.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.secondary)
                                        .padding(6)
                                        .background(OledTheme.cardElevated, in: Circle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(OledTheme.cardElevated.opacity(0.65))
                            )
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(OledTheme.cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(OledTheme.borderSubtle, lineWidth: 1))
        )
    }
}
