import SwiftUI

/// Ultra-dim pure-black OLED crimson clock inspired by Apple iOS StandBy Night Mode.
struct NightModeView: View {
    @ObservedObject var viewModel: iPhoneDeckViewModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let now = context.date
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 12) {
                    Text(now.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                        .font(.system(size: 112, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(OledTheme.nightCrimson.opacity(0.72))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)

                    HStack(spacing: 18) {
                        Text(now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)).uppercased())
                        if let macBat = viewModel.metrics.batteryPercent {
                            Text("MAC \(macBat)%")
                        }
                        Text("iPHONE \(viewModel.iphoneBatteryPercent)%")
                    }
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(OledTheme.nightCrimson.opacity(0.45))

                    Text("Toca para salir del Modo Noche")
                        .font(.caption2)
                        .foregroundStyle(OledTheme.nightCrimson.opacity(0.28))
                        .padding(.top, 8)
                }
                .padding(24)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.isNightModeManual = false
                if viewModel.autoNightScheduleEnabled {
                    viewModel.setAutoNightSchedule(false)
                }
            }
        }
    }
}
