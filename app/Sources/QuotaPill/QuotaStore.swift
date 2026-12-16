import AppKit
import Observation

@MainActor @Observable
final class QuotaStore {
    private(set) var reports: [HarnessReport] = []
    private(set) var failure: String?
    /// When each tool (by harness id) last had a good reading. Kept when a
    /// refresh fails, so an error can say how old the last reading is.
    private(set) var lastReadings: [String: Date] = [:]
    /// Each tool's last good report. When the whole check fails, the panel and
    /// the menu bar show these by their age, fresh or old (design §4.7).
    @ObservationIgnored private var lastGood: [String: HarnessReport] = [:]
    /// When the last full refresh finished, whether it worked or not.
    private(set) var lastAttempt: Date?
    private(set) var isLoading = false

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private let collect: (Bool) async throws -> [HarnessReport]
    @ObservationIgnored private let log: (String) -> Void

    /// - Parameters:
    ///   - collect: Runs the collector; its argument marks a manual refresh.
    ///   - log: Where the causes the panel does not show go, for diagnosis.
    init(
        collect: @escaping (Bool) async throws -> [HarnessReport] = { try await Collector.collect(force: $0) },
        log: @escaping (String) -> Void = { NSLog("%@", $0) }
    ) {
        self.collect = collect
        self.log = log
    }

    func start(interval: TimeInterval = 120) {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Stops the refresh timer and the wake observer. Called when the app quits.
    func stop() {
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    @discardableResult
    func refresh(force: Bool = false) -> Task<Void, Never>? {
        guard !isLoading else { return nil }
        isLoading = true
        return Task {
            defer {
                isLoading = false
                lastAttempt = .now
            }
            do {
                reports = try await collect(force)
                remember(reports)
                failure = nil
                // A source that failed comes back as an error report, which the
                // panel shows without its cause: keep the cause in the log.
                for report in reports where report.status == .error {
                    log("Harness Gauge: \(report.name) usage read failed: \(report.message ?? "no message")")
                }
            } catch {
                // The failure is not about one tool: each keeps its last good
                // reading. Alerts are not involved: the collector fires them.
                reports = lastGood.keys.sorted().compactMap { lastGood[$0] }
                failure = error.localizedDescription
                // The panel says only "Couldn't check usage. Try Refresh."; the
                // technical cause goes to the log for diagnosis.
                log("Harness Gauge: usage check failed: \(error.localizedDescription)")
            }
        }
    }

    /// Notes when each tool's reading was taken, only for readings the panel
    /// shows: with a 5-hour or weekly limit.
    private func remember(_ collected: [HarnessReport]) {
        for report in collected where report.status == .ok || report.status == .stale {
            guard let asOf = report.dataAsOf, !Status.limits(of: report).isEmpty else { continue }
            lastReadings[report.harness] = asOf
            lastGood[report.harness] = report
        }
    }
}
