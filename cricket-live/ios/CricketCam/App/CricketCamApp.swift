import SwiftUI

@main
struct CricketCamApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .onAppear {
                    // Never let the phone go to sleep mid-match.
                    UIApplication.shared.isIdleTimerDisabled = true
                    model.start()
                }
        }
    }
}
