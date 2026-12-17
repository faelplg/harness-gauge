import AppKit
import Foundation
import SwiftUI
import Testing
@testable import HarnessGauge

/// The collector's pace forecast in the app: state, reason lines, VoiceOver
/// values and the meter (AC-G3 to AC-G6, AC-G15, AC-G21, CDO blocker).
struct PaceTests {
    private let now = Fixture.now

    /// The prototype's pace-attention fixture as src/pace.ts reports it:
    /// 0.70 pp/min to 45%, reset in 2h 10m, runs out 77.15 min from now.
    static var paceAttention: [String: Any] { Fixture.pace("runsOut", projected: 137.2, runsOutIn: 77.15) }

    private func claude(_ windows: [[String: Any]]) throws -> [ToolStatus] {
        Fixture.tools([try Fixture.report(windows: windows), try Fixture.report("codex", windows: [Fixture.fiveHour(16, resetIn: 260)])])
    }

    private func row(_ window: [String: Any]) throws -> LimitRowModel {
        let tools = try claude([window])
        return try #require(PanelText.rows(tools[0], now: now).first)
    }

    // MARK: AC-G3

    @Test func paceAttentionRunsOutInAbout1h17m() throws {
        let tools = try claude([Fixture.fiveHour(45, pace: Self.paceAttention)])
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .runsOut, text: "45%"))
        let row = try #require(PanelText.rows(tools[0], now: now).first)
        #expect(row.glyph == .runsOut)
        #expect(row.reason == "At this pace it runs out in ~1h 17m · resets in 2h 10m")
        #expect(row.accessibilityLabel == "Claude Code, 5-hour limit")
        #expect(row.accessibilityValue
            == "runs out before reset, 45% used, at this pace it runs out in about 1 h 17 min, resets in 2 h 10 min")
        #expect(Bar.accessibilityValue(tools, now: now)
            == "Claude Code, 5-hour limit, 45% used, runs out before reset, runs out in about 1 h 17 min, resets in 2 h 10 min. "
            + "Codex, 5-hour limit, 16% used, lasts until reset, resets in 4 h 20 min")
        let projection = try #require(row.projection)
        #expect(abs(projection - 1.372) < 1e-9)
    }

    @Test func aProjectionUnder100LastsWithItsPercentByReset() throws {
        let row = try row(Fixture.fiveHour(30, resetIn: 190, pace: Fixture.pace("lasts", projected: 68.96)))
        #expect(row.glyph == .lasts)
        #expect(row.reason == "At this pace ~69% by reset · resets in 3h 10m")
        #expect(row.accessibilityValue == "lasts until reset, 30% used, at this pace about 69% by reset, resets in 3 h 10 min")
        // Rounding never lifts a projection under 100 to "~100%".
        let near = try self.row(Fixture.fiveHour(60, pace: Fixture.pace("lasts", projected: 99.6)))
        #expect(near.reason == "At this pace ~99% by reset · resets in 2h 10m")
    }

    @Test func aFlatPaceLastsAtItsCurrentPercent() throws {
        let row = try row(Fixture.fiveHour(72, pace: Fixture.pace("lasts", projected: 72)))
        #expect(row.glyph == .lasts)
        #expect(row.reason == "At this pace ~72% by reset · resets in 2h 10m")
        // The projection equals the fill: no dashed segment, no end mark.
        #expect(row.projection == 0.72)
        let geometry = MeterGeometry(fraction: row.fraction, projection: row.projection, width: 200)
        #expect(geometry.projection == nil)
        #expect(geometry.endMark == nil)
    }

    @Test func thePaceIsPreferredOverThePlainRule() throws {
        // 85% would be attention on the plain rule; the pace says it lasts.
        let slow = try claude([Fixture.fiveHour(85, pace: Fixture.pace("lasts", projected: 92))])
        #expect(slow[0].barLimit?.state == .lasts)
        #expect(Bar.segments(slow)[0].glyph == .lasts)
        // 45% would last on the plain rule; the pace says it runs out.
        let fast = try claude([Fixture.fiveHour(45, pace: Self.paceAttention)])
        #expect(fast[0].barLimit?.state == .runsOut)
        // Without a pace the plain rule is the fallback.
        let plain = try claude([Fixture.fiveHour(85)])
        #expect(plain[0].barLimit?.state == .runsOut)
    }

    // MARK: AC-G4

    @Test func tooEarlyToProjectFollowsThePlainPercent() throws {
        let lasts = try row(Fixture.fiveHour(3, resetIn: 296, pace: Fixture.pace("lasts", basis: "early")))
        #expect(lasts.glyph == .lasts)
        #expect(lasts.reason == "Too early to project a pace · 3% used · resets in 4h 56m")
        let attention = try claude([Fixture.fiveHour(85, pace: Fixture.pace("runsOut", basis: "early"))])
        let row = try #require(PanelText.rows(attention[0], now: now).first)
        #expect(row.glyph == .runsOut)
        #expect(row.reason == "Too early to project a pace · already at 85% · resets in 2h 10m")
        #expect(row.accessibilityValue
            == "runs out before reset, 85% used, too early to project a pace, no run-out estimate yet, resets in 2 h 10 min")
        #expect(Bar.accessibilityValue(attention, now: now).hasPrefix(
            "Claude Code, 5-hour limit, 85% used, runs out before reset, too early to project a pace, no run-out estimate yet, resets in 2 h 10 min"))
        #expect(row.projection == nil)
    }

    // MARK: AC-G5

    @Test func aPendingChangeKeepsTheGlyphAndSaysSo() throws {
        let pickedUp = try claude([Fixture.fiveHour(58, resetIn: 150, pace: Fixture.pace("lasts", projected: 140, runsOutIn: 40, pending: "runsOut"))])
        #expect(Bar.segments(pickedUp)[0].glyph == .lasts)
        let up = try #require(PanelText.rows(pickedUp[0], now: now).first)
        #expect(up.glyph == .lasts)
        #expect(up.reason == "Pace picked up: at this pace it runs out in ~40m · resets in 2h 30m. Glyph changes if the next reading agrees.")
        #expect(up.accessibilityValue == "lasts until reset, 58% used, pace picked up, at this pace it runs out in about 40 min, "
            + "resets in 2 h 30 min, glyph changes if the next reading agrees")
        #expect(Bar.accessibilityValue(pickedUp, now: now).hasPrefix(
            "Claude Code, 5-hour limit, 58% used, lasts until reset, pace picked up, runs out in about 40 min if the next reading agrees, resets in 2 h 30 min"))

        let slowed = try row(Fixture.fiveHour(70, pace: Fixture.pace("runsOut", projected: 85, pending: "lasts")))
        #expect(slowed.glyph == .runsOut)
        #expect(slowed.reason == "Pace slowed: at this pace ~85% by reset · resets in 2h 10m. Glyph changes if the next reading agrees.")
    }

    @Test func theNextAgreeingReadingChangesTheGlyph() throws {
        let agreed = try row(Fixture.fiveHour(64, resetIn: 140, pace: Fixture.pace("runsOut", projected: 150, runsOutIn: 30)))
        #expect(agreed.glyph == .runsOut)
        #expect(agreed.reason == "At this pace it runs out in ~30m · resets in 2h 20m")
        #expect(!agreed.reason.contains("Glyph changes"))
    }

    // MARK: AC-G6

    @Test func aReachedLimitSaysSoWithItsReset() throws {
        let reached = try row(Fixture.fiveHour(100, resetIn: 65, pace: Fixture.pace("reached", basis: "limit")))
        #expect(reached.glyph == .reached)
        #expect(reached.reason == "Limit reached · resets in 1h 05m")
        #expect(reached.projection == nil)
        // 100% is reached even if a forecast says otherwise: a reported fact.
        let odd = try row(Fixture.fiveHour(100, pace: Fixture.pace("lasts", projected: 100)))
        #expect(odd.glyph == .reached)
        let unknown = try row(Fixture.window("five_hour", minutes: 300, pct: 100, resetIn: nil, pace: Fixture.pace("reached", basis: "limit")))
        #expect(unknown.reason == "Limit reached · reset time unknown")
    }

    // MARK: CDO blocker: attention never without its reason

    /// Every way a row can be in attention, with or without a forecast: the
    /// window, then exactly what the row shows, what VoiceOver reads for the
    /// row, and the Claude Code part of the item's value.
    static var attentionCases: [(window: [String: Any], reason: String, rowValue: String, itemValue: String)] { [
        (Fixture.fiveHour(45, pace: paceAttention),
         "At this pace it runs out in ~1h 17m · resets in 2h 10m",
         "runs out before reset, 45% used, at this pace it runs out in about 1 h 17 min, resets in 2 h 10 min",
         "Claude Code, 5-hour limit, 45% used, runs out before reset, runs out in about 1 h 17 min, resets in 2 h 10 min"),
        (Fixture.fiveHour(45, pace: Fixture.pace("runsOut", projected: 137)),
         "At this pace it runs out before reset · resets in 2h 10m",
         "runs out before reset, 45% used, at this pace it runs out before reset, resets in 2 h 10 min",
         "Claude Code, 5-hour limit, 45% used, runs out before reset, no run-out estimate yet, resets in 2 h 10 min"),
        (Fixture.fiveHour(85, pace: Fixture.pace("runsOut", basis: "early")),
         "Too early to project a pace · already at 85% · resets in 2h 10m",
         "runs out before reset, 85% used, too early to project a pace, no run-out estimate yet, resets in 2 h 10 min",
         "Claude Code, 5-hour limit, 85% used, runs out before reset, too early to project a pace, no run-out estimate yet, resets in 2 h 10 min"),
        (Fixture.fiveHour(70, pace: Fixture.pace("runsOut", projected: 85, pending: "lasts")),
         "Pace slowed: at this pace ~85% by reset · resets in 2h 10m. Glyph changes if the next reading agrees.",
         "runs out before reset, 70% used, pace slowed, at this pace about 85% by reset, no run-out estimate yet, "
            + "resets in 2 h 10 min, glyph changes if the next reading agrees",
         "Claude Code, 5-hour limit, 70% used, runs out before reset, no run-out estimate yet, pace slowed, "
            + "glyph changes if the next reading agrees, resets in 2 h 10 min"),
        // B2: the first reading forecasting "lasts" keeps the confirmed run-out time while the glyph waits.
        (Fixture.fiveHour(70, pace: Fixture.pace("runsOut", projected: 85, confirmedIn: 40, pending: "lasts")),
         "Pace slowed: at this pace ~85% by reset (was running out in ~40m) · resets in 2h 10m. Glyph changes if the next reading agrees.",
         "runs out before reset, 70% used, pace slowed, at this pace about 85% by reset, was running out in about 40 min, "
            + "resets in 2 h 10 min, glyph changes if the next reading agrees",
         "Claude Code, 5-hour limit, 70% used, runs out before reset, runs out in about 40 min, pace slowed, "
            + "glyph changes if the next reading agrees, resets in 2 h 10 min"),
        (Fixture.fiveHour(85),
         "Already at 85% · resets in 2h 10m",
         "runs out before reset, 85% used, no run-out estimate yet, resets in 2 h 10 min",
         "Claude Code, 5-hour limit, 85% used, runs out before reset, no run-out estimate yet, resets in 2 h 10 min"),
        (Fixture.window("five_hour", minutes: 300, pct: 85, resetIn: nil),
         "Already at 85% · reset time unknown",
         "runs out before reset, 85% used, no run-out estimate yet, reset time unknown",
         "Claude Code, 5-hour limit, 85% used, runs out before reset, no run-out estimate yet, reset time unknown"),
    ] }

    /// B2: once the clock passes the kept run-out time while the reading is
    /// still current, the row and the item say it has passed, never "0 min",
    /// and keep the pending explanation.
    @Test func aKeptRunOutTimeThatHasPassedIsNotACountdown() throws {
        let tools = try claude([Fixture.fiveHour(70, pace: Fixture.pace("runsOut", projected: 85, confirmedIn: 40, pending: "lasts"))])
        let later = now.addingTimeInterval(45 * 60)
        let row = try #require(PanelText.rows(tools[0], now: later).first)
        #expect(row.glyph == .runsOut)
        #expect(row.reason == "Pace slowed: at this pace ~85% by reset (earlier run-out estimate has passed) · resets in 1h 25m. "
            + "Glyph changes if the next reading agrees.")
        #expect(row.accessibilityValue == "runs out before reset, 70% used, pace slowed, at this pace about 85% by reset, "
            + "earlier run-out estimate has passed, resets in 1 h 25 min, glyph changes if the next reading agrees")
        let item = Bar.accessibilityValue(tools, now: later)
        #expect(item.hasPrefix("Claude Code, 5-hour limit, 70% used, runs out before reset, earlier run-out estimate has passed, "
            + "pace slowed, glyph changes if the next reading agrees, resets in 1 h 25 min. "))
        #expect(!item.contains("0 min,"))
        // Exactly at the kept time it has passed too; a minute before, it still counts down.
        let atTime = Bar.accessibilityValue(tools, now: now.addingTimeInterval(40 * 60))
        #expect(atTime.contains("earlier run-out estimate has passed, pace slowed"))
        let before = Bar.accessibilityValue(tools, now: now.addingTimeInterval(39 * 60))
        #expect(before.contains("runs out in about 1 min, pace slowed"))
    }

    static var attentionWindows: [[String: Any]] { attentionCases.map { $0.window } }

    @Test func anAttentionRowAlwaysExplainsItselfInWordsAndSpeech() throws {
        let codex = "Codex, 5-hour limit, 16% used, lasts until reset, resets in 4 h 20 min"
        for expected in Self.attentionCases {
            let tools = try claude([expected.window])
            let row = try #require(PanelText.rows(tools[0], now: now).first)
            #expect(row.glyph == .runsOut)
            #expect(row.reason == expected.reason)
            #expect(row.accessibilityLabel == "Claude Code, 5-hour limit")
            #expect(row.accessibilityValue == expected.rowValue)
            #expect(Bar.accessibilityValue(tools, now: now) == "\(expected.itemValue). \(codex)")
        }
    }

    // MARK: AC-G21

    @Test func noTextShowsAProjectedPercentAbove100() throws {
        // A projection past 100 is always "runs out", even from a forecast that calls it lasting.
        let inconsistent = try row(Fixture.fiveHour(45, pace: Fixture.pace("lasts", projected: 137)))
        #expect(inconsistent.reason == "At this pace it runs out before reset · resets in 2h 10m")
        let windows = Self.attentionWindows + [
            Fixture.fiveHour(45, pace: Fixture.pace("lasts", projected: 137)),
            Fixture.fiveHour(58, pace: Fixture.pace("lasts", projected: 140, runsOutIn: 40, pending: "runsOut")),
            Fixture.fiveHour(60, pace: Fixture.pace("lasts", projected: 99.6)),
            Fixture.fiveHour(100, pace: Fixture.pace("reached", basis: "limit")),
        ]
        for window in windows {
            let tools = try claude([window])
            let rows = PanelText.rows(tools[0], now: now)
            let texts = Bar.segments(tools).compactMap(\.text) + [Bar.accessibilityValue(tools, now: now)]
                + rows.flatMap { [$0.pctText, $0.reason, $0.accessibilityValue] }
            for text in texts {
                // Any "N%" in any text is at most 100, and any "N% by reset" at most 99.
                for match in text.matches(of: /(\d+)% by reset/) {
                    #expect((Int(match.1) ?? 0) <= 99, "\(text)")
                }
                for match in text.matches(of: /(\d+)%/) {
                    #expect((Int(match.1) ?? 0) <= 100, "\(text)")
                }
            }
            for row in rows {
                #expect(row.fraction <= 1)
                if (row.projection ?? 0) >= 1 { #expect(row.reason.contains("runs out"), "\(row.reason)") }
            }
        }
    }

    @Test func fillAndProjectionNeverPassTheTrackAndTheEndMarkShowsOnlyPast100() {
        let width: CGFloat = 200
        let over = MeterGeometry(fraction: 0.45, projection: 1.372, width: width)
        #expect(over.fill == 90)
        let overSegment: ClosedRange<CGFloat> = 90...200
        #expect(over.projection == overSegment)
        let mark = over.endMark
        #expect(mark != nil)
        #expect((mark?.maxX ?? .infinity) <= width)
        #expect((mark?.minX ?? -1) >= width - MeterGeometry.markWidth)
        #expect((mark?.height ?? 0) > MeterGeometry.height)

        let under = MeterGeometry(fraction: 0.30, projection: 0.69, width: width)
        let underSegment: ClosedRange<CGFloat> = 60...138
        #expect(under.projection == underSegment)
        #expect(under.endMark == nil)
        #expect(MeterGeometry(fraction: 0.5, projection: 1.0, width: width).endMark == nil)
        #expect(MeterGeometry(fraction: 0.5, projection: 1.0001, width: width).endMark != nil)
        #expect(MeterGeometry(fraction: 0.5, projection: 0.4, width: width).projection == nil)
        #expect(MeterGeometry(fraction: 0.5, projection: .infinity, width: width).endMark == nil)
        for (fraction, projection) in [(0.0, 3.0), (1.4, 9.0), (0.99, 1.01), (-1, 2)] {
            let g = MeterGeometry(fraction: fraction, projection: projection, width: width)
            #expect(g.fill <= width && g.fill >= 0)
            #expect((g.projection?.upperBound ?? 0) <= width)
            #expect((g.endMark?.maxX ?? 0) <= width)
        }
    }

    @Test func aMalformedForecastIsDroppedAndTheRowKeepsThePlainRule() throws {
        let tools = try claude([Fixture.fiveHour(85, pace: ["state": "bogus", "basis": "pace"])])
        #expect(tools[0].barLimit?.pace == nil)
        #expect(tools[0].barLimit?.state == .runsOut)
        let pending = try claude([Fixture.fiveHour(40, pace: Fixture.pace("lasts", projected: 60, pending: "reached"))])
        #expect(pending[0].barLimit?.pace?.pending == nil)
    }

    @Test func theCollectorJSONDecodes() throws {
        let json = """
        [{"harness":"claude","name":"Claude Code","short":"CC","status":"ok","dataAsOf":"2026-12-14T11:59:00.000Z",
          "windows":[{"id":"five_hour","label":"5h","windowMinutes":300,"usedPct":45,"resetsAt":"2026-12-14T14:10:00.000Z",
            "pace":{"state":"runsOut","basis":"pace","projectedPct":137.2,"runsOutAt":"2026-12-14T13:17:09.000Z","pending":null}}]}]
        """
        let reports = try Collector.decoder.decode([HarnessReport].self, from: Data(json.utf8))
        let pace = try #require(reports.first?.windows.first?.pace)
        #expect(pace.state == .runsOut)
        #expect(pace.basis == .pace)
        #expect(pace.projectedPct == 137.2)
        #expect(pace.pending == nil)
        #expect(pace.runsOutAt == ISO8601DateFormatter().date(from: "2026-12-14T13:17:09Z"))
    }
}

/// The meter as drawn: the end mark's pixels appear only past 100%, and no
/// part of the meter is drawn right of the track.
@MainActor
struct MeterRenderTests {
    private static let width: CGFloat = 200
    private static let pad: CGFloat = 6
    private static let scale: CGFloat = 2

    private func render(projection: Double?, theme: Theme) throws -> Bitmap {
        let view = Meter(fraction: 0.45, color: theme.tint(.runsOut), projection: projection, theme: theme)
            .frame(width: Self.width)
            .padding(Self.pad)
            .background(theme.surface.color)
        let renderer = ImageRenderer(content: view)
        renderer.scale = Self.scale
        return try Bitmap(try #require(renderer.cgImage))
    }

    /// Pixels of the state colour in a rectangle given in points.
    private func statePixels(_ bitmap: Bitmap, _ rect: CGRect, theme: Theme) -> Int {
        bitmap.crop(rect.applying(CGAffineTransform(scaleX: Self.scale, y: Self.scale)))
            .pixels(near: theme.tint(.runsOut), tolerance: 24).count
    }

    /// CDO blocker in the drawn panel: the attention row draws its reason line.
    @Test func theAttentionRowDrawsItsReasonLine() throws {
        let tools = Fixture.tools([try Fixture.report(windows: [Fixture.fiveHour(45, pace: PaceTests.paceAttention)])])
        for theme in Theme.all {
            let sink = RenderedRegions()
            let view = PanelContent(tools: tools, lastAttempt: nil, now: Fixture.now, theme: theme, animated: false)
                .overlayPreferenceValue(CaptureRegionKey.self) { regions in
                    GeometryReader { proxy in
                        let _ = sink.record(regions.map { ($0.id, $0.color, proxy[$0.bounds]) })
                        Color.clear
                    }
                }
            let renderer = ImageRenderer(content: view)
            renderer.scale = Self.scale
            let bitmap = try Bitmap(try #require(renderer.cgImage))
            let reason = sink.regions.first { $0.0 == "Claude Code, 5-hour limit: reason" }
            let region = try #require(reason)
            let ink = bitmap.crop(region.2.applying(CGAffineTransform(scaleX: Self.scale, y: Self.scale)))
                .pixels(near: region.1, tolerance: 3).count
            #expect(ink >= 40, "attention reason line not drawn in \(theme.name)")
            // Wide enough for the whole sentence, not a truncated stub.
            #expect(region.2.width > 200, "attention reason line \(region.2.width) pt wide in \(theme.name)")
        }
    }

    /// Design §6 (2026-12-15): the panel title is the main text colour
    /// (--lw-paper-fg on paper, --lw-paper on night), never the ember or signal
    /// accent that reads as part of the "limit reached" alert.
    @Test func thePanelTitleIsTheMainTextColour() throws {
        let tools = Fixture.tools([try Fixture.report(windows: [Fixture.fiveHour(100, pace: Fixture.pace("reached", basis: "limit"))])])
        for theme in Theme.all {
            let sink = RenderedRegions()
            let view = PanelContent(tools: tools, lastAttempt: nil, now: Fixture.now, theme: theme, animated: false)
                .overlayPreferenceValue(CaptureRegionKey.self) { regions in
                    GeometryReader { proxy in
                        let _ = sink.record(regions.map { ($0.id, $0.color, proxy[$0.bounds]) })
                        Color.clear
                    }
                }
            let renderer = ImageRenderer(content: view)
            renderer.scale = Self.scale
            let bitmap = try Bitmap(try #require(renderer.cgImage))
            let found = sink.regions.first { $0.0 == "title" }
            let title = try #require(found)
            #expect(title.1 == theme.text, "title region declared in \(title.1.hex) in \(theme.name)")
            let crop = bitmap.crop(title.2.applying(CGAffineTransform(scaleX: Self.scale, y: Self.scale)))
            let ink = crop.pixels(near: theme.text, tolerance: 3).count
            #expect(ink >= 40, "title not drawn in the main text colour in \(theme.name)")
            for accent in [Tokens.signal, Tokens.emberDeep, Tokens.danger] {
                let tinted = crop.pixels(near: accent, tolerance: 24).count
                #expect(tinted == 0, "title has \(tinted) pixels near \(accent.hex) in \(theme.name)")
            }
        }
    }

    /// B3: just past 100% (99.8% used, 100.1% projected) the row's meter still
    /// draws the end mark, though no dashed segment fits.
    @Test func theEndMarkShowsJustPast100ThroughThePanelRow() throws {
        let tools = Fixture.tools([try Fixture.report(windows: [
            Fixture.fiveHour(99.8, pace: Fixture.pace("runsOut", projected: 100.1, runsOutIn: 1)),
        ])])
        let row = try #require(PanelText.rows(tools[0], now: Fixture.now).first)
        #expect(row.projection == 1.001)
        for theme in Theme.all {
            let sink = RenderedMeters()
            let view = PanelContent(tools: tools, lastAttempt: nil, now: Fixture.now, theme: theme, animated: false)
                .overlayPreferenceValue(MeterRegionKey.self) { meters in
                    GeometryReader { proxy in
                        let _ = sink.record(meters.map { ($0.id, $0.color, $0.endMark, proxy[$0.bounds]) })
                        Color.clear
                    }
                }
            let renderer = ImageRenderer(content: view)
            renderer.scale = Self.scale
            let bitmap = try Bitmap(try #require(renderer.cgImage))
            let found = sink.meters.first { $0.0 == "Claude Code, 5-hour limit: meter" }
            let meter = try #require(found)
            #expect(meter.2, "the row does not ask for an end mark in \(theme.name)")
            let above = CGRect(x: meter.3.maxX - MeterGeometry.markWidth, y: meter.3.minY - MeterGeometry.markOverhang,
                               width: MeterGeometry.markWidth, height: MeterGeometry.markOverhang)
            let pixels = bitmap.crop(above.applying(CGAffineTransform(scaleX: Self.scale, y: Self.scale)))
                .pixels(near: meter.1, tolerance: 24).count
            #expect(pixels >= 4, "no end mark at 99.8% / 100.1% in \(theme.name)")
        }
    }

    /// M4: the status item's button carries the label and the value VoiceOver reads (AC-G15).
    @Test func theStatusItemButtonCarriesTheVoiceOverValue() throws {
        let tools = Fixture.tools([try Fixture.report(windows: [Fixture.fiveHour(45, pace: PaceTests.paceAttention)])])
        let button = NSButton(frame: .zero)
        StatusItemController.apply(
            tools, now: Fixture.now, theme: Theme(appearance: .light, increaseContrast: false), highlighted: false,
            height: 22, scale: 2, to: button
        )
        let value = button.accessibilityValue() as? String
        #expect(value == Bar.accessibilityValue(tools, now: Fixture.now))
        #expect((value ?? "").contains("runs out before reset, runs out in about 1 h 17 min, resets in 2 h 10 min"))
        #expect(button.accessibilityLabel() == "Harness Gauge, 5-hour limits")
        #expect(button.image != nil)
    }

    @Test func theEndMarkIsDrawnPast100AndNotBelow() throws {
        for theme in Theme.all {
            let over = try render(projection: 1.372, theme: theme)
            let under = try render(projection: 0.9, theme: theme)
            // Above the track, at its last points: only the end mark draws there.
            let aboveEnd = CGRect(x: Self.pad + Self.width - MeterGeometry.markWidth, y: Self.pad - MeterGeometry.markOverhang,
                                  width: MeterGeometry.markWidth, height: MeterGeometry.markOverhang)
            #expect(statePixels(over, aboveEnd, theme: theme) >= 4, "no end mark in \(theme.name)")
            #expect(statePixels(under, aboveEnd, theme: theme) == 0, "end mark under 100% in \(theme.name)")
            // Right of the track: nothing.
            let right = CGRect(x: Self.pad + Self.width, y: 0, width: Self.pad, height: MeterGeometry.height + 2 * Self.pad)
            #expect(statePixels(over, right, theme: theme) == 0, "drawn right of the track in \(theme.name)")
            // The dashed projection fills part of the track between the fill and the end.
            let between = CGRect(x: Self.pad + Self.width * 0.6, y: Self.pad, width: Self.width * 0.3, height: MeterGeometry.height)
            #expect(statePixels(over, between, theme: theme) > 0, "no projected segment in \(theme.name)")
            let plain = try render(projection: nil, theme: theme)
            #expect(statePixels(plain, between, theme: theme) == 0)
        }
    }
}

@MainActor
private final class RenderedMeters {
    private(set) var meters: [(String, RGB, Bool, CGRect)] = []

    func record(_ meters: [(String, RGB, Bool, CGRect)]) {
        self.meters = meters
    }
}

@MainActor
private final class RenderedRegions {
    private(set) var regions: [(String, RGB, CGRect)] = []

    func record(_ regions: [(String, RGB, CGRect)]) {
        self.regions = regions
    }
}
