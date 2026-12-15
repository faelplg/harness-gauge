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

/// A meter of the panel, its state colour and whether it must draw the end
/// mark. Debug builds publish one per meter, so the capture gate can sample the
/// end mark and the space right of the track (AC-G21). Release builds publish nothing.
struct MeterRegion {
    let id: String
    let color: RGB
    let endMark: Bool
    let bounds: Anchor<CGRect>
}

struct MeterRegionKey: PreferenceKey {
    static var defaultValue: [MeterRegion] { [] }

    static func reduce(value: inout [MeterRegion], nextValue: () -> [MeterRegion]) {
        value += nextValue()
    }
}

extension View {
    @ViewBuilder
    func captureMeter(_ id: String, _ color: RGB, endMark: Bool) -> some View {
        #if DEBUG
        anchorPreference(key: MeterRegionKey.self, value: .bounds) { [MeterRegion(id: id, color: color, endMark: endMark, bounds: $0)] }
        #else
        self
        #endif
    }
}
