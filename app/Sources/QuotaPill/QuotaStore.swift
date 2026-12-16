import AppKit
import Observation

@MainActor @Observable
final class QuotaStore {
    private(set) var reports: [HarnessReport] = []
    private(set) var failure: String?
    /// When each tool (by harness id) last had a good reading. Kept when a
    /// refresh fails, so the error can say how old the last reading is, while
    /// the readings themselves are dropped (AC25).
    private(set) var lastReadings: [String: Date] = [:]
    /// When the last full refresh finished, whether it worked or not.
    private(set) var lastAttempt: Date?
    private(set) var isLoading = false

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private let collect: (Bool) async throws -> [HarnessReport]

    /// - Parameter collect: Runs the collector; its argument marks a manual refresh.
    init(collect: @escaping (Bool) async throws -> [HarnessReport] = { try await Collector.collect(force: $0) }) {
        self.collect = collect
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
            } catch {
                reports = []
                failure = error.localizedDescription
                // The panel says only "Couldn't check usage. Try Refresh."; the
                // technical cause goes to the log for diagnosis.
                NSLog("Harness Gauge: usage check failed: %@", error.localizedDescription)
            }
        }
    }

    /// Notes when each tool's reading was taken, only for readings the panel
    /// shows: with a 5-hour or weekly limit.
    private func remember(_ collected: [HarnessReport]) {
        for report in collected where report.status == .ok || report.status == .stale {
            guard let asOf = report.dataAsOf, !Status.limits(of: report).isEmpty else { continue }
            lastReadings[report.harness] = asOf
        }
    }
}
