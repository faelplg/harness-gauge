import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = QuotaStore()
    private var controller: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = StatusItemController(store: store)
        store.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stop()
        store.stop()
    }
}

#if DEBUG
// Debug builds only: render the captures from fixtures and exit, without starting the app.
if CommandLine.arguments.contains("--render-captures") {
    exit(MainActor.assumeIsolated { Captures.run(CommandLine.arguments) })
}
// Debug builds only: render the UI pre-review shots (#48) and exit.
if CommandLine.arguments.contains("--render-shots") {
    exit(MainActor.assumeIsolated { Shots.run(CommandLine.arguments) })
}
#endif

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
    // Debug builds only: measure the item on the real menu bar from fixtures, print and exit.
    if CommandLine.arguments.contains("--measure") {
        let measure = Measure(arguments: CommandLine.arguments)
        app.delegate = measure
        app.setActivationPolicy(.accessory)
        app.run()
    }
    #endif
    let delegate = AppDelegate()
    app.delegate = delegate
    // Keep the app out of the Dock when running the binary from a checkout, too.
    app.setActivationPolicy(.accessory)
    app.run()
}
