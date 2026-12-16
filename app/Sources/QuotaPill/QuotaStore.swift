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
    private(set) var refreshing: Set<String> = []

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private let collect: (String?, Bool) async throws -> [HarnessReport]
    @ObservationIgnored private var fullRefreshRevision = 0

    init(collect: @escaping (String?, Bool) async throws -> [HarnessReport] = Collector.collect) {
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

    func isRefreshing(_ harness: String) -> Bool {
        isLoading || refreshing.contains(harness)
    }

    @discardableResult
    func refresh(force: Bool = false) -> Task<Void, Never>? {
        guard !isLoading else { return nil }
        isLoading = true
        fullRefreshRevision += 1
        return Task {
            defer {
                isLoading = false
                lastAttempt = .now
            }
            do {
                reports = try await collect(nil, force)
                remember(reports)
                failure = nil
            } catch {
                reports = []
                failure = error.localizedDescription
            }
        }
    }

    @discardableResult
    func refresh(harness: String) -> Task<Void, Never>? {
        guard !isRefreshing(harness) else { return nil }
        refreshing.insert(harness)
        // A newer full refresh supersedes results for a single source.
        let revision = fullRefreshRevision
        return Task {
            defer { refreshing.remove(harness) }
            do {
                let collected = try await collect(harness, true)
                guard revision == fullRefreshRevision else { return }
                remember(collected)
                for report in collected {
                    if let index = reports.firstIndex(where: { $0.harness == report.harness }) {
                        reports[index] = report
                    }
                }
            } catch {
                guard revision == fullRefreshRevision,
                      let index = reports.firstIndex(where: { $0.harness == harness }) else { return }
                let previous = reports[index]
                reports[index] = HarnessReport(
                    harness: previous.harness, name: previous.name,
                    status: .error, plan: nil, windows: [], message: error.localizedDescription,
                    dataAsOf: nil, staleAge: nil
                )
            }
        }
    }

    /// Notes when each tool's reading was taken, for readings with numbers.
    private func remember(_ collected: [HarnessReport]) {
        for report in collected where report.status == .ok || report.status == .stale {
            guard let asOf = report.dataAsOf else { continue }
            lastReadings[report.harness] = asOf
        }
    }
}
