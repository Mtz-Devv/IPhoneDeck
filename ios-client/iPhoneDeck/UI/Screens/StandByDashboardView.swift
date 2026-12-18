import SwiftUI

struct StandByDashboardView: View {
    @ObservedObject var viewModel: iPhoneDeckViewModel
    let isLandscape: Bool

    var body: some View {
        VStack(spacing: 8) {
            if isLandscape {
                HStack(spacing: 10) {
                    leftColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    DeskCommandCenterView(viewModel: viewModel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    rightTelemetryColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 10) {
                        leftColumn
                        DeskCommandCenterView(viewModel: viewModel)
                        rightTelemetryColumn
                    }
                }
            }

            if !viewModel.marketQuotes.isEmpty {
                cryptoTickerBar
            }
        }
    }

    // MARK: - Left Column: Clock + Dual Battery + Weather

    private var leftColumn: some View {
        VStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                let date = context.date
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                            .font(.system(size: isLandscape ? 54 : 62, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                        Text(date.formatted(.dateTime.second(.twoDigits)))
                            .font(.system(size: 20, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OledTheme.accentCyan)
                    }

                    Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide)).capitalized)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        batteryPill(
                            icon: "laptopcomputer",
                            percent: viewModel.metrics.batteryPercent,
                            charging: viewModel.metrics.isCharging ?? false,
                            accent: OledTheme.accentGreen
                        )
                        batteryPill(
                            icon: "iphone",
                            percent: viewModel.iphoneBatteryPercent,
                            charging: viewModel.iphoneIsCharging,
                            accent: OledTheme.accentBlue
                        )
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(OledTheme.cardSurface)
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(OledTheme.borderSubtle, lineWidth: 1))
                )
            }

            weatherCard
        }
    }

    private var weatherCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: viewModel.weather.symbolName)
                    .font(.system(size: 28))
                    .symbolRenderingMode(.multicolor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.weather.isLoaded ? "\(viewModel.weather.temperatureC)°C" : "--°C")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("\(viewModel.weather.conditionLabel) · \(viewModel.weather.cityName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            if !viewModel.weather.hourlyForecast.isEmpty {
                HStack(spacing: 6) {
                    ForEach(viewModel.weather.hourlyForecast) { pt in
                        VStack(spacing: 3) {
                            Text(pt.hourLabel)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Image(systemName: pt.symbolName)
                                .font(.system(size: 12))
                                .symbolRenderingMode(.multicolor)
                            Text("\(pt.tempC)°")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(OledTheme.cardElevated, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(OledTheme.cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(OledTheme.borderSubtle, lineWidth: 1))
        )
    }

    private func batteryPill(icon: String, percent: Int?, charging: Bool, accent: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent)
            Text(percent.map { "\($0)%" } ?? "AC")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
            if charging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(OledTheme.accentAmber)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(OledTheme.cardElevated, in: Capsule())
    }

    // MARK: - Right Column: Telemetry Gauges + Sparklines + Pomodoro

    private var rightTelemetryColumn: some View {
        let m = viewModel.metrics
        let ramPct = m.ramTotalGb > 0 ? min(100, (m.ramUsedGb / m.ramTotalGb) * 100.0) : 0

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                ArcGaugeCard(
                    title: "CPU",
                    valueText: String(format: "%.0f%%", m.cpuPercent),
                    subtitle: String(format: "%.0f°C SoC", m.tempCelsius),
                    progress: min(1.0, max(0.0, m.cpuPercent / 100.0)),
                    accent: OledTheme.accentCyan
                )
                ArcGaugeCard(
                    title: "RAM",
                    valueText: String(format: "%.0f%%", ramPct),
                    subtitle: String(format: "%.1f/%.0f GB", m.ramUsedGb, max(1, m.ramTotalGb)),
                    progress: min(1.0, max(0.0, ramPct / 100.0)),
                    accent: OledTheme.accentGreen
                )
            }

            HStack(spacing: 8) {
                SparklineMetricCard(
                    title: "RED ↓",
                    valueText: formatThroughput(m.netRxKBps),
                    samples: viewModel.netRxHistory,
                    accent: OledTheme.accentBlue
                )
                SparklineMetricCard(
                    title: "RED ↑",
                    valueText: formatThroughput(m.netTxKBps),
                    samples: viewModel.netTxHistory,
                    accent: OledTheme.accentPurple
                )
            }

            pomodoroMiniBar
        }
    }

    private var pomodoroMiniBar: some View {
        let mins = viewModel.pomodoroRemainingSeconds / 60
        let secs = viewModel.pomodoroRemainingSeconds % 60
        return HStack(spacing: 10) {
            Image(systemName: "timer")
                .foregroundStyle(OledTheme.accentAmber)
            Text(String(format: "%02d:%02d", mins, secs))
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
            Spacer()
            Button {
                viewModel.togglePomodoro()
            } label: {
                Image(systemName: viewModel.pomodoroRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 32, height: 28)
                    .background(OledTheme.accentAmber, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            Button {
                viewModel.resetPomodoro(minutes: 25)
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(OledTheme.cardElevated, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(OledTheme.cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OledTheme.borderSubtle, lineWidth: 1))
        )
    }

    private var cryptoTickerBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(viewModel.marketQuotes) { q in
                    HStack(spacing: 5) {
                        Text(q.symbol)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                        Text(formatUsd(q.priceUsd))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%+.1f%%", q.change24h))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(q.change24h >= 0 ? OledTheme.accentGreen : OledTheme.accentRed)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(OledTheme.cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(OledTheme.borderSubtle, lineWidth: 1))
        )
    }

    private func formatThroughput(_ kbps: Double) -> String {
        if kbps >= 1024 {
            return String(format: "%.1f MB/s", kbps / 1024.0)
        }
        return String(format: "%.0f KB/s", kbps)
    }

    private func formatUsd(_ price: Double) -> String {
        if price >= 1000 {
            return String(format: "$%.0f", price)
        } else if price >= 10 {
            return String(format: "$%.2f", price)
        } else {
            return String(format: "$%.3f", price)
        }
    }
}

private struct ArcGaugeCard: View {
    let title: String
    let valueText: String
    let subtitle: String
    let progress: Double
    let accent: Color

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .trim(from: 0.15, to: 0.85)
                    .stroke(Color.white.opacity(0.1), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(90))
                Circle()
                    .trim(from: 0.15, to: 0.15 + (0.70 * progress))
                    .stroke(accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(90))
                    .animation(.easeOut(duration: 0.35), value: progress)

                VStack(spacing: 1) {
                    Text(title)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(valueText)
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 68, height: 68)

            Text(subtitle)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(OledTheme.cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(OledTheme.borderSubtle, lineWidth: 1))
        )
    }
}

private struct SparklineMetricCard: View {
    let title: String
    let valueText: String
    let samples: [Double]
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(accent)
            }

            GeometryReader { geo in
                Path { path in
                    guard samples.count >= 2 else { return }
                    let maxVal = max(samples.max() ?? 1.0, 1.0)
                    let stepX = geo.size.width / CGFloat(samples.count - 1)
                    for (idx, val) in samples.enumerated() {
                        let x = CGFloat(idx) * stepX
                        let y = geo.size.height * (1.0 - CGFloat(val / maxVal))
                        if idx == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .frame(height: 28)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(OledTheme.cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OledTheme.borderSubtle, lineWidth: 1))
        )
    }
}
