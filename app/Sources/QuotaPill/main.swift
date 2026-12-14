import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = QuotaStore()
    private var controller: PanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = PanelController(store: store)
        controller.show()
        self.controller = controller
        store.start()
    }
}

#if DEBUG
// Debug builds only: render the pill captures and exit, without starting the app.
if CommandLine.arguments.contains("--render-captures") {
    exit(MainActor.assumeIsolated { Captures.run(CommandLine.arguments) })
}
#endif

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
