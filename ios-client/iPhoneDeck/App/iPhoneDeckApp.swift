import SwiftUI

@main
struct iPhoneDeckApp: App {
    @StateObject private var viewModel = iPhoneDeckViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(viewModel: viewModel)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .onChange(of: scenePhase, initial: true) { _, newPhase in
                    switch newPhase {
                    case .active:
                        viewModel.onAppActive()
                    case .background:
                        viewModel.onAppBackground()
                    default:
                        break
                    }
                }
        }
    }
}
