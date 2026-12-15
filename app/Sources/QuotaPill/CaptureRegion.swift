import SwiftUI

/// A text region of the panel and the colour it must be drawn in. Debug
/// builds publish one per panel text, so the capture gate can sample each
/// region of the rendered panel on its own (AC-G11, AC-G12). Release builds
/// publish nothing.
struct CaptureRegion {
    let id: String
    let color: RGB
    let bounds: Anchor<CGRect>
}

struct CaptureRegionKey: PreferenceKey {
    static var defaultValue: [CaptureRegion] { [] }

    static func reduce(value: inout [CaptureRegion], nextValue: () -> [CaptureRegion]) {
        value += nextValue()
    }
}

extension View {
    @ViewBuilder
    func captureRegion(_ id: String, _ color: RGB) -> some View {
        #if DEBUG
        anchorPreference(key: CaptureRegionKey.self, value: .bounds) { [CaptureRegion(id: id, color: color, bounds: $0)] }
        #else
        self
        #endif
    }
}
