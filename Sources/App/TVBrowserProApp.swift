import SwiftUI
import TVBrowserCore

@main
struct TVBrowserProApp: App {
    @StateObject private var store: BrowserStore

    init() {
        // 1. Start crash handlers, stdout/stderr pipe capture, and Apple TV Diagnostic Log Port (:8090)
        // BEFORE initializing WebKit/UI so every startup or runtime error is readable immediately over LAN.
        TVBPLogger.shared.bootstrap()
        DiagnosticLogServer.shared.remotePortProvider = {
            iPhoneRemoteServer.shared.activePort
        }
        DiagnosticLogServer.shared.start(preferredPort: 8090)

        let browserStore = BrowserStore()
        _store = StateObject(wrappedValue: browserStore)

        iPhoneRemoteServer.shared.delegate = browserStore
        iPhoneRemoteServer.shared.start(preferredPort: 8080)
    }

    var body: some Scene {
        WindowGroup {
            BrowserScreenView(store: store)
                .preferredColorScheme(.dark)
        }
    }
}
