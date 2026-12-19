import SwiftUI
import AVFoundation

@main
struct KavitaYomiageApp: App {
    @StateObject private var settings = AppSettings.shared

    init() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
        }
    }
}
