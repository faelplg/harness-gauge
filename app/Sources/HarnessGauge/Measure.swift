#if DEBUG
import AppKit

/// Debug builds only (AC-G17): shows the item on the real menu bar for each
/// fixture scenario, prints its width and whether macOS shows it, then exits.
/// Read-only: it never moves, hides or touches other menu bar items, and it
/// shows fixture readings, never real usage.
///
///     HarnessGauge --measure --fixture <captures-fixture.json>
@MainActor
final class Measure: NSObject, NSApplicationDelegate {
    private let arguments: [String]
    private var controller: StatusItemController?

    init(arguments: [String]) {
        self.arguments = arguments
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let index = arguments.firstIndex(of: "--fixture"), index + 1 < arguments.count,
              let data = FileManager.default.contents(atPath: arguments[index + 1]),
              let fixture = try? Collector.decoder.decode(CaptureFixture.self, from: data)
        else {
            FileHandle.standardError.write(Data("Usage: HarnessGauge --measure --fixture <captures-fixture.json>\n".utf8))
            exit(2)
        }
        // A store that is never started, so nothing is collected.
        let controller = StatusItemController(store: QuotaStore { _ in [] })
        controller.frozen = true
        self.controller = controller

        let screen = NSScreen.main
        print("Machine: \(Self.model())")
        if let screen {
            let notch = screen.auxiliaryTopLeftArea != nil ? "yes" : "no"
            print("Screen: \(Int(screen.frame.width))x\(Int(screen.frame.height)) pt, scale \(screen.backingScaleFactor), notch: \(notch)")
        }
        print("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        print("Appearance of the item: \(controller.theme.name)\n")
        print("Menu bar thickness: \(NSStatusBar.system.thickness) pt (the item image is drawn at this height)\n")
        print("content: BarView layout width. image: the button's image size. button: the button's frame.")
        print("item: the status item window measured on the menu bar; item - content is the button overhead.\n")
        print("| fixture | content width (pt) | image (pt) | button (pt) | item width (pt) | item height (pt) | overhead (pt) | visible |")
        print("| --- | --- | --- | --- | --- | --- | --- | --- |")
        step(fixture.scenarios[...], fixture: fixture)
    }

    private func step(_ scenarios: ArraySlice<CaptureFixture.Scenario>, fixture: CaptureFixture) {
        guard let scenario = scenarios.first, let controller else {
            controller?.stop()
            exit(0)
        }
        controller.show(scenario.tools(now: fixture.now), now: fixture.now)
        // Let the menu bar lay the item out before reading its frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                let window = controller.item.button?.window
                let width = window?.frame.width ?? 0
                let height = window?.frame.height ?? 0
                let onScreen = window.map { w in
                    w.occlusionState.contains(.visible)
                        && NSScreen.screens.contains { $0.frame.contains(w.frame) }
                } ?? false
                let content = BarRenderer.width(Bar.segments(scenario.tools(now: fixture.now)), theme: controller.theme)
                let image = controller.item.button?.image?.size ?? .zero
                let button = controller.item.button?.frame.size ?? .zero
                let f = { (value: CGFloat) in String(format: "%.1f", value) }
                print("| \(scenario.name) | \(f(content)) | \(f(image.width))x\(f(image.height)) | \(f(button.width))x\(f(button.height)) | \(f(width)) | \(f(height)) | \(f(width - content)) | \(onScreen ? "yes" : "no") |")
                self.step(scenarios.dropFirst(), fixture: fixture)
            }
        }
    }

    private static func model() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
#endif
