import SwiftUI

@main
struct YourAverageVideoPlayerApp: App {
    @State private var controller = PlayerController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(controller)
                .onOpenURL { controller.openIncoming($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: controller.enteredBackground()
            case .active: controller.enteredForeground()
            default: break
            }
        }
    }
}
