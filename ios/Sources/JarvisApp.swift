import SwiftUI

@main
struct JarvisApp: App {
    init() { PCLink.shared.startIfEnabled() }

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(Assistant.shared)
                .environmentObject(AppSettings.shared)
                .environmentObject(PCLink.shared)
                .preferredColorScheme(.dark)
        }
    }
}
