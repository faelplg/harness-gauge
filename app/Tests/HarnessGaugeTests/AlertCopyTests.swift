import Foundation
import Testing
@testable import HarnessGauge

struct AlertCopyTests {
    private struct Fixtures: Decodable {
        struct Case: Decodable {
            struct Notification: Decodable {
                let body: String
            }

            let name: String
            let report: HarnessReport
            let panel: String
            let notification: Notification
        }

        let now: Date
        let cases: [Case]
    }

    @Test func panelReasonsMatchSharedAlertCopy() throws {
        let source = URL(fileURLWithPath: #filePath)
        let root = source.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("test/fixtures/alert-copy.json"))
        let fixtures = try Collector.decoder.decode(Fixtures.self, from: data)

        for fixture in fixtures.cases {
            let tools = Status.tools(reports: [fixture.report], now: fixtures.now, lastAttempt: fixtures.now)
            let tool = try #require(tools.first { $0.tool.rawValue == fixture.report.harness })
            let row = try #require(PanelText.rows(tool, now: fixtures.now).first)
            let window = try #require(fixture.report.windows.first)
            #expect(row.reason == fixture.panel, Comment(rawValue: fixture.name))

            // Apply §4.7 to the actual row text and compare with the same body
            // that Bun expects from the production notifier.
            let reason = row.reason.replacingOccurrences(of: ". Glyph changes if the next reading agrees.", with: "")
            var parts = reason.components(separatedBy: " · ")
            if window.resetsAt.map({ $0 > fixtures.now }) != true { parts.removeLast() }
            if row.pctText == "100%" { parts.removeFirst() }
            let body = parts.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." }.joined(separator: " ")
            #expect(body == fixture.notification.body, Comment(rawValue: fixture.name))
        }
    }
}
