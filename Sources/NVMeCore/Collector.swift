import AppKit
import Foundation

/// Samples every discovered NVMe device on a timer while the app runs.
///
/// Collection is deliberately app-lifetime only (no LaunchAgent): the timer is
/// backed by catch-up collections at launch and on wake, because timers do not
/// fire while the machine sleeps.
@MainActor
public final class Collector {
    public private(set) var devices: [(device: NVMeDevice, id: Int64)] = []
    public private(set) var lastCollected: Date?
    public private(set) var lastError: String?
    /// Invoked after every collection attempt, successful or not: `didInsert`
    /// is true when at least one sample was stored, `error` is the collector's
    /// current error text. Both are passed by value so handlers need not
    /// retain the collector, which would retain-cycle through this property.
    public var onCollected: (@MainActor (_ didInsert: Bool, _ error: String?) -> Void)?

    private let store: HistoryStore
    private let discover: @Sendable () -> [NVMeDevice]
    private let readSample: @Sendable (_ bsdName: String, _ now: Date) throws -> SampleRow
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var isRunning = false
    private var lifecycleGeneration = 0
    private var cycleTask: Task<Void, Never>?
    private var cycleGeneration: Int?
    private var lastAttemptFinishedAt: Date?

    public init(
        store: HistoryStore,
        discover: @escaping @Sendable () -> [NVMeDevice] = DeviceLocator.discover,
        readSample: @escaping @Sendable (_ bsdName: String, _ now: Date) throws -> SampleRow = { bsdName, now in
            SampleRow(snapshot: try SMARTReader.read(bsdName: bsdName, now: now))
        }
    ) {
        self.store = store
        self.discover = discover
        self.readSample = readSample
    }

    /// Stops lifecycle-owned work. An already-running IOKit or SQLite operation
    /// may finish, but its result cannot update state or schedule another cycle.
    public func stop() {
        isRunning = false
        lifecycleGeneration &+= 1
        timer?.invalidate()
        timer = nil
        cycleTask?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    public var intervalMinutes: Int {
        SettingsKey.clampedInterval(UserDefaults.standard.integer(forKey: SettingsKey.intervalMinutes))
    }

    public var nextFireDate: Date? { timer?.fireDate }

    public func start() async {
        guard !isRunning else { return }
        isRunning = true
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        installWakeObserver(for: generation)
        await collect(force: false)
    }

    public func refreshDevices() async {
        guard let errors = await refreshDevices(for: nil) else { return }
        lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    /// Reads and stores one sample per device.
    /// `force == false` skips devices sampled less than one interval ago, which
    /// is what makes launch/wake catch-up idempotent.
    public func collect(force: Bool) async {
        let requestedGeneration = lifecycleGeneration
        while let task = cycleTask {
            if cycleGeneration == requestedGeneration, !force {
                await task.value
                return
            }
            await task.value
            guard requestedGeneration == lifecycleGeneration else { return }
        }
        guard requestedGeneration == lifecycleGeneration else { return }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runCycle(generation: requestedGeneration, force: force)
        }
        cycleTask = task
        cycleGeneration = requestedGeneration
        await task.value
    }

    public func setInterval(minutes: Int) {
        let clamped = SettingsKey.clampedInterval(minutes)
        UserDefaults.standard.set(clamped, forKey: SettingsKey.intervalMinutes)
        guard isRunning else { return }
        rearmTimer(for: lifecycleGeneration)
    }

    private func runCycle(generation: Int, force: Bool) async {
        defer {
            if cycleGeneration == generation {
                cycleTask = nil
                cycleGeneration = nil
            }
        }
        guard isCurrent(generation) else { return }

        guard let discoveryErrors = await refreshDevices(for: generation), isCurrent(generation) else {
            return
        }
        let now = Date()
        let interval = Double(intervalMinutes) * 60
        let readSample = self.readSample
        var collectedAny = false
        var errors = discoveryErrors

        for entry in devices {
            guard isCurrent(generation) else { return }
            do {
                if !force, let last = try await store.lastSampleTimestamp(deviceID: entry.id) {
                    guard isCurrent(generation) else { return }
                    let age = now.timeIntervalSince1970 - Double(last)
                    if age < interval - 60 { continue }
                }
                let bsdName = entry.device.bsdName
                let row = try await Task.detached(priority: .utility) {
                    try readSample(bsdName, now)
                }.value
                guard isCurrent(generation) else { return }
                try await store.insert(row: row, deviceID: entry.id, replace: force)
                guard isCurrent(generation) else { return }
                collectedAny = true
            } catch {
                errors.append("\(entry.device.bsdName): \(error)")
            }
        }

        guard isCurrent(generation) else { return }
        if collectedAny { lastCollected = now }
        lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        lastAttemptFinishedAt = Date()
        rearmTimer(for: generation)
        onCollected?(collectedAny, lastError)
    }

    /// Discovers and upserts devices. A lifecycle generation prevents a stale
    /// detached discovery from publishing after `stop()`.
    private func refreshDevices(for generation: Int?) async -> [String]? {
        let discover = self.discover
        let discovered = await Task.detached(priority: .utility) {
            discover()
        }.value
        guard generation.map(isCurrent) ?? true else { return nil }

        var resolved: [(device: NVMeDevice, id: Int64)] = []
        var errors: [String] = []
        for device in discovered {
            guard generation.map(isCurrent) ?? true else { return nil }
            do {
                let id = try await store.upsertDevice(device)
                guard generation.map(isCurrent) ?? true else { return nil }
                resolved.append((device, id))
            } catch {
                errors.append("\(device.bsdName): \(error)")
            }
        }
        guard generation.map(isCurrent) ?? true else { return nil }
        devices = resolved
        if resolved.isEmpty {
            errors.append("No NVMe device with SMART support was found")
        }
        return errors
    }

    private func isCurrent(_ generation: Int) -> Bool {
        !Task.isCancelled && generation == lifecycleGeneration
    }

    private func installWakeObserver(for generation: Int) {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.lifecycleGeneration == generation else { return }
                await self.collect(force: false)
            }
        }
    }

    /// Rearms exactly once from an attempt's completion. An already-expired
    /// deadline waits a full interval rather than spinning at one-second cadence.
    private func rearmTimer(for generation: Int) {
        guard isRunning, generation == lifecycleGeneration else { return }
        timer?.invalidate()
        let interval = Double(intervalMinutes) * 60
        let candidate = (lastAttemptFinishedAt ?? Date()).addingTimeInterval(interval)
        let fireDate = candidate > Date() ? candidate : Date().addingTimeInterval(interval)
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.lifecycleGeneration == generation else { return }
                await self.collect(force: false)
            }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
