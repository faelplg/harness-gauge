import AppKit
import Foundation
import Testing
@testable import QuotaPill

/// The UI pre-review shots (#48): the set of PNGs, the manifest, byte-identical
/// output across runs, and a real Increase Contrast pass.
@MainActor
struct ShotsTests {
    init() { _ = NSApplication.shared }

    /// A fixture with every scenario the shots map a state to.
    private func fixture() throws -> CaptureFixture {
        let now = Fixture.now
        let ok = [try Fixture.report(), try Fixture.report("codex")]
        let failed = try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil, message: "EACCES: permission denied")
        let notFound = { (harness: String) in
            try Fixture.report(harness, status: "unavailable", windows: [], minutesAgo: nil, message: "No session yet.")
        }
        func scenario(_ name: String, _ reports: [HarnessReport], loading: Bool? = nil) -> CaptureFixture.Scenario {
            .init(name: name, reports: reports, loading: loading, failure: nil,
                  lastAttempt: loading == true ? nil : now.addingTimeInterval(-60), lastReadings: ["codex": now.addingTimeInterval(-7200)])
        }
        return CaptureFixture(
            now: now,
            scenarios: [
                scenario("all-ok", ok),
                scenario("pace-attention", [try Fixture.report(windows: [Fixture.fiveHour(85)]), ok[1]]),
                scenario("codex-done", [ok[0], try Fixture.report("codex", windows: [Fixture.fiveHour(100)])]),
                scenario("stale", [ok[0], try Fixture.report("codex", status: "stale", windows: [Fixture.fiveHour(62)], minutesAgo: 3 * 24 * 60)]),
                scenario("error", [ok[0], failed]),
                scenario("loading", [], loading: true),
                scenario("empty", [try notFound("claude"), try notFound("codex")]),
            ],
            notification: .init(title: "t", body: "b")
        )
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("shots-\(UUID().uuidString)", isDirectory: true)
    }

    private func pngs(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".png") }.sorted()
    }

    @Test func thePlanCoversEveryPanelStateThemeAndBarBackground() {
        let files = Set(Shots.plan.map(\.file))
        #expect(files.count == Shots.plan.count, "a file name is used twice")
        let states = ["lasts", "runs-out", "reached", "old-data", "error", "loading", "empty"]
        #expect(Shots.states.map(\.state) == states)
        for state in states {
            #expect(files.contains("panel-\(state)-light.png"))
            #expect(files.contains("panel-\(state)-dark.png"))
            #expect(files.contains("panel-\(state)-increase-contrast.png"))
            for hex in ["ffffff", "ececec", "d6d6d6", "000000", "1f1f22", "3a3a3a"] {
                #expect(files.contains("menubar-\(state)-\(hex).png"))
            }
        }
        #expect(files.count == 7 * 3 + 7 * 6)
    }

    @Test func twoRunsWriteTheSameBytesAndTheManifestListsExactlyThePNGs() throws {
        let fixture = try fixture()
        let (first, second) = (temporaryDirectory(), temporaryDirectory())
        defer { for dir in [first, second] { try? FileManager.default.removeItem(at: dir) } }
        let written = try Shots.render(fixture, pr: 47, sha: String(repeating: "a", count: 40), to: first)
        try Shots.render(fixture, pr: 47, sha: String(repeating: "a", count: 40), to: second)

        #expect(written == Shots.plan.map(\.file))
        #expect(try pngs(in: first) == written.sorted())
        for name in written + ["manifest.json"] {
            let a = try Data(contentsOf: first.appendingPathComponent(name))
            let b = try Data(contentsOf: second.appendingPathComponent(name))
            // A Bool, not the Data: Swift Testing would print every byte of both on failure.
            let same = a == b
            #expect(same, "\(name) differs between two runs")
        }

        let manifest = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: first.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        let listed = try #require(manifest["files"] as? [[String: Any]]).compactMap { $0["file"] as? String }
        #expect(listed.sorted() == (try pngs(in: first)))
        #expect(manifest["pr"] as? Int == 47)
        #expect(manifest["sha"] as? String == String(repeating: "a", count: 40))
        #expect((manifest["limitations"] as? String)?.contains("no panel shadow") == true)
    }

    /// ImageRenderer's first renders of a view in a process differ slightly by
    /// what was drawn before; a shot keeps only the settled render, so drawing
    /// the plan in reverse order gives the same bytes as the command's order.
    @Test func aShotDoesNotDependOnWhatWasRenderedBefore() throws {
        let fixture = try fixture()
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Shots.render(fixture, pr: 47, sha: String(repeating: "a", count: 40), to: dir)
        var differing: [String] = []
        for shot in Shots.plan.reversed() {
            if try Shots.png(shot, fixture: fixture) != Data(contentsOf: dir.appendingPathComponent(shot.file)) {
                differing.append(shot.file)
            }
        }
        #expect(differing.isEmpty, "\(differing)")
    }

    /// Feeds `settle` a fixed sequence of renders, one letter per render.
    private func settle(_ sequence: String, warmup: Int = Shots.warmup) throws -> String {
        var renders = sequence.map { Data(String($0).utf8) }.makeIterator()
        return String(decoding: try Shots.settle({ renders.next() }, name: "test", warmup: warmup), as: UTF8.self)
    }

    @Test func settleKeepsTheRenderAfterTheWarmup() throws {
        // The warmup itself repeats, then the settled render follows.
        #expect(try settle("XXYYY", warmup: 2) == "Y")
        #expect(try settle("XXXYYY") == "Y")
        // The bar's real pattern: three warmup renders, then the settled one.
        #expect(try settle("DDDFFF") == "F")
        // A second candidate that has not repeated yet may replace the first.
        #expect(try settle("WWWABBB") == "B")
    }

    @Test func settleFailsOnARenderThatFlips() {
        #expect(throws: CollectorError.self) { try settle("ABABAA", warmup: 0) }
        #expect(throws: CollectorError.self) { try settle("ABABAA") }
        // Changing after two identical renders is a failure, not a new candidate.
        #expect(throws: CollectorError.self) { try settle("WWWYYZZZ") }
    }

    @Test func settleFailsWithoutEnoughRenders() {
        // Never three in a row within the cap of eight renders.
        #expect(throws: CollectorError.self) { try settle("WWWABCDE") }
        // The renderer gives nothing.
        #expect(throws: CollectorError.self) { try settle("") }
        #expect(throws: CollectorError.self) { try settle("WWWYY") }
    }

    /// AC8: the Increase Contrast pass is really drawn with Increase Contrast.
    /// The views take every colour from `Theme`, never from the system, so the
    /// pass sets `Theme.increaseContrast`; its pixels must carry the Increase
    /// Contrast track edge and border, and the normal light panel must not.
    @Test func theIncreaseContrastPassDrawsTheIncreaseContrastColours() throws {
        let fixture = try fixture()
        let normal = Theme(appearance: Shots.increaseContrastAppearance, increaseContrast: false)
        let high = Theme(appearance: Shots.increaseContrastAppearance, increaseContrast: true)
        #expect(normal.lineStrong != high.lineStrong)
        func bitmap(_ file: String) throws -> Bitmap {
            let shot = try #require(Shots.plan.first { $0.file == file })
            let image = try #require(NSBitmapImageRep(data: try Shots.png(shot, fixture: fixture))?.cgImage)
            return try Bitmap(image)
        }
        for (state, _) in Shots.states {
            let base = try bitmap("panel-\(state)-\(Shots.increaseContrastAppearance.rawValue).png")
            let contrast = try bitmap("panel-\(state)-increase-contrast.png")
            let differs = base.pixels != contrast.pixels
            #expect(differs, "\(state): the Increase Contrast pass draws the same pixels")
            let strong = contrast.pixels(near: high.lineStrong, tolerance: 1).count
            #expect(strong > 200, "\(state): \(strong) pixels in the Increase Contrast edge colour")
            #expect(base.pixels(near: high.lineStrong, tolerance: 1).count < strong / 10, "\(state): the normal panel uses the Increase Contrast edge")
        }
    }
}
