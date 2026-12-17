import AppKit
import Foundation
import Testing
@testable import HarnessGauge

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

    /// The renderer's cache draws a view's first renders in a process slightly
    /// differently; a shot drawn on its own gets the command's warmup pass, so
    /// drawing every shot alone, in reverse order and before the command runs,
    /// gives the bytes the command writes.
    @Test func aShotDoesNotDependOnWhatWasRenderedBefore() throws {
        let fixture = try fixture()
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let alone = try Shots.plan.reversed().map { ($0.file, try Shots.png($0, fixture: fixture)) }
        try Shots.render(fixture, pr: 47, sha: String(repeating: "a", count: 40), to: dir)
        let differing = try alone.filter { file, png in png != (try Data(contentsOf: dir.appendingPathComponent(file))) }.map(\.0)
        #expect(differing.isEmpty, "\(differing)")
    }

    /// The check pass: a shot that draws different bytes after it was written
    /// fails the run, names the shot, and leaves no manifest, not even one
    /// from an earlier run.
    @Test func aShotThatChangesBeforeTheCheckFailsTheRunAndLeavesNoManifest() throws {
        let fixture = try fixture()
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = dir.appendingPathComponent("manifest.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: manifest)
        let flaky = "panel-error-dark.png"
        var draws: [String: Int] = [:]
        // Draws a shot's name; the flaky shot draws something else from its third draw, the check pass.
        let draw: Shots.Draw = { shot in
            draws[shot.file, default: 0] += 1
            return Data((shot.file == flaky && draws[shot.file]! >= 3 ? "changed" : shot.file).utf8)
        }
        do {
            try Shots.render(fixture, pr: 47, sha: String(repeating: "a", count: 40), to: dir, draw: draw)
            Issue.record("the run passed although \(flaky) changed")
        } catch CollectorError.failed(let message) {
            #expect(message.contains(flaky), "\(message)")
            #expect(!message.contains("panel-error-light.png"), "\(message)")
        }
        #expect(!FileManager.default.fileExists(atPath: manifest.path), "a manifest is left after a failed check")
        // Every shot was drawn three times: warmup, write, check. Never more.
        #expect(Set(draws.values) == [3], "\(draws)")

        // The same drawing without the change passes and writes the manifest.
        draws = [:]
        let steady: Shots.Draw = { shot in Data(shot.file.utf8) }
        let written = try Shots.render(fixture, pr: 47, sha: String(repeating: "a", count: 40), to: dir, draw: steady)
        #expect(written == Shots.plan.map(\.file))
        #expect(FileManager.default.fileExists(atPath: manifest.path))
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
