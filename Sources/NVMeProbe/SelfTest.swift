import Foundation
import NVMeCore
import SQLite3

/// Deterministic assertions for the aggregation, storage and transfer layers.
///
/// This is the project's test suite: XCTest and swift-testing are unavailable
/// with a CommandLineTools-only toolchain, so the checks ship as a CLI command.
enum SelfTest {
    static func run() async {
        var failures = 0
        let root = FileManager.default.temporaryDirectory
            .appending(path: "nvme-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let checks: [(String, () async throws -> Void)] = [
            ("bucket deltas", checkBucketDeltas),
            ("bucket hit test", checkBucketHitTest),
            ("bucket alignment", checkBucketAlignment),
            ("daylight saving span", checkDaylightSavingSpan),
            ("counter reset", checkCounterReset),
            ("gauge aggregation", checkGaugeAggregation),
            ("baseline delta", checkBaselineDelta),
            ("overflow-safe deltas", checkOverflowSafeDeltasAndRate),
            ("insert dedup", { try await checkInsertDedup(root) }),
            ("csv round-trip", { try await checkCSVRoundTrip(root) }),
            ("db round-trip", { try await checkDatabaseRoundTrip(root) }),
            ("safe export destination", { try await checkSafeExportDestination(root) }),
            ("live database import", { try await checkLiveDatabaseImport(root) }),
            ("safe seed arguments", { try await checkSeedArguments(root) }),
            ("database merge bounds", { try await checkDatabaseMergeBounds(root) }),
            ("counter saturation", checkSaturation),
            ("sample layout", { try await checkSampleLayout(root) }),
            ("fresh sample visible", { try await checkFreshSampleVisible(root) }),
            ("device identity", { try await checkDeviceIdentity(root) }),
            ("schema v1 migration", { try await checkSchemaV1Migration(root) }),
            ("schema v2 repair", { try await checkSchemaV2Repair(root) }),
            ("csv strict stream", { try await checkCSVStrictStream(root) }),
            ("history window", { try await checkHistoryWindow(root) }),
            ("collector isolation", { try await checkCollectorIsolation(root) })
        ]

        for (name, check) in checks {
            do {
                try await check()
                print("PASS \(name)")
            } catch {
                failures += 1
                print("FAIL \(name): \(error)")
            }
        }

        print(failures == 0 ? "all \(checks.count) checks passed" : "\(failures) check(s) failed")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - Shared helpers

    /// Test fixture device with a unique storage key, shared by the storage,
    /// migration and stream checks.
    static func device(serial: String, model: String = "Test NVMe") -> NVMeDevice {
        NVMeDevice(
            bsdName: "disk9",
            model: model,
            serial: serial,
            storageKey: "serial:\(serial)",
            firmware: "1.0",
            capacityBytes: 500_277_792_768
        )
    }

    static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw ProbeError.failed(message) }
    }
}
