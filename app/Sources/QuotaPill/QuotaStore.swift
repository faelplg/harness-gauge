import AppKit
import Observation

@MainActor @Observable
final class QuotaStore {
    private(set) var reports: [HarnessReport] = []
    private(set) var lastUpdated: Date?
    /// When each harness was last collected: its data age when the source has no own timestamp.
    private(set) var fetchedAt: [String: Date] = [:]
    private(set) var failure: String?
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

    func isRefreshing(_ harness: String) -> Bool {
        isLoading || refreshing.contains(harness)
    }

    @discardableResult
    func refresh(force: Bool = false) -> Task<Void, Never>? {
        guard !isLoading else { return nil }
        isLoading = true
        fullRefreshRevision += 1
        return Task {
            defer { isLoading = false }
            do {
                reports = try await collect(nil, force)
                let now = Date.now
                lastUpdated = now
                fetchedAt = Dictionary(reports.map { ($0.harness, now) }, uniquingKeysWith: { first, _ in first })
                failure = nil
            } catch {
                reports = []
                lastUpdated = nil
                fetchedAt = [:]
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
                for report in collected {
                    if let index = reports.firstIndex(where: { $0.harness == report.harness }) {
                        reports[index] = report
                        fetchedAt[report.harness] = .now
                    }
                }
            } catch {
                guard revision == fullRefreshRevision,
                      let index = reports.firstIndex(where: { $0.harness == harness }) else { return }
                let previous = reports[index]
                reports[index] = HarnessReport(
                    harness: previous.harness, name: previous.name, short: previous.short,
                    status: .error, plan: nil, windows: [], message: error.localizedDescription,
                    dataAsOf: nil, staleAge: nil
                )
                fetchedAt[harness] = nil
            }
        }
    }
}
