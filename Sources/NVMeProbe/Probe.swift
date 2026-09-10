import Foundation
import NVMeCore

@main
enum Probe {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first else {
            usage()
            exit(2)
        }
        let rest = Array(arguments.dropFirst())
        guard let handler = commands[command] else {
            FileHandle.standardError.write(Data("unknown command '\(command)'\n".utf8))
            usage()
            exit(2)
        }

        do {
            try await handler(rest)
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }

    private static let commands: [String: @Sendable ([String]) async throws -> Void] = [
        "snapshot": { _ in try snapshot() },
        "collect": { _ in try await collect() },
        "stats": { _ in try await stats() },
        "series": { args in try await series(args) },
        "export-csv": { args in try await exportCSV(args) },
        "export-db": { args in try await exportDB(args) },
        "import": { args in try await importFile(args) },
        "seed": { args in try await seed(args) },
        "selftest": { _ in await SelfTest.run() },
        "help": { _ in usage() },
        "-h": { _ in usage() },
        "--help": { _ in usage() }
    ]

    static func usage() {
        print(
            """
            usage: NVMeProbe <command> [args]

              snapshot                       read SMART for the first NVMe device (no DB access)
              collect                        store one sample per device
              stats                          database path, device/sample counts, first/last sample
              series <attribute> <range>     TSV buckets; range = day|week|month|year
              export-csv <path>              write the whole history as CSV
              export-db <path>               write a standalone copy of the database
              import <path>                  merge a .csv or .sqlite export
              seed --output <new.sqlite> [--days N] [--interval-minutes M]
              selftest                       run aggregation/storage/transfer assertions

            The database location follows $NVME_MONITOR_DB, else
            ~/Library/Application Support/NVMeMonitor/history.sqlite
            """
        )
    }

    // MARK: - Commands

    static func firstDevice() throws -> NVMeDevice {
        guard let device = DeviceLocator.discover().first else {
            throw SMARTError.noDevice("no NVMe device found")
        }
        return device
    }

    static func snapshot() throws {
        let device = try firstDevice()
        let snapshot = try SMARTReader.read(bsdName: device.bsdName)
        print("bsd=\(device.bsdName)")
        print("model=\(device.model)")
        print("serial=\(device.serial ?? "-")")
        print("firmware=\(device.firmware)")
        print("capacity_bytes=\(device.capacityBytes)")
        print("critical_warning=\(snapshot.criticalWarning)")
        print("temperature_c=\(snapshot.temperatureCelsius)")
        print("available_spare=\(snapshot.availableSpare)")
        print("available_spare_threshold=\(snapshot.availableSpareThreshold)")
        print("percentage_used=\(snapshot.percentageUsed)")
        print("data_units_written=\(snapshot.dataUnitsWritten)")
        print("written_tb=\(String(format: "%.6f", snapshot.writtenTB))")
        print("data_units_read=\(snapshot.dataUnitsRead)")
        print("read_tb=\(String(format: "%.6f", snapshot.readTB))")
        print("host_write_commands=\(snapshot.hostWriteCommands)")
        print("host_read_commands=\(snapshot.hostReadCommands)")
        print("controller_busy_time=\(snapshot.controllerBusyTime)")
        print("power_cycles=\(snapshot.powerCycles)")
        print("power_on_hours=\(snapshot.powerOnHours)")
        print("unsafe_shutdowns=\(snapshot.unsafeShutdowns)")
        print("media_errors=\(snapshot.mediaErrors)")
        print("error_log_entries=\(snapshot.errorLogEntries)")
    }

    static func collect() async throws {
        let store = try HistoryStore()
        for device in DeviceLocator.discover() {
            let id = try await store.upsertDevice(device)
            let snapshot = try SMARTReader.read(bsdName: device.bsdName)
            try await store.insert(snapshot, deviceID: id, replace: true)
            print("inserted ts=\(SampleRow.timestamp(at: snapshot.timestamp)) serial=\(device.serial ?? "-")")
        }
    }

    static func stats() async throws {
        let store = try HistoryStore()
        let counts = try await store.counts()
        print("db=\(store.url.path)")
        print("devices=\(counts.devices)")
        print("samples=\(counts.samples)")
        print("first=\(iso(counts.firstTS))")
        print("last=\(iso(counts.lastTS))")
        for device in try await store.devices() {
            let count = try await store.sampleCount(deviceID: device.id)
            print("device serial=\(device.serial ?? "-") model=\(device.model) bsd=\(device.device.bsdName) samples=\(count)")
        }
    }

    static func series(_ arguments: [String]) async throws {
        guard arguments.count >= 2,
              let attribute = SMARTAttribute(rawValue: arguments[0]),
              let range = ChartRange(rawValue: arguments[1])
        else {
            let names = SMARTAttribute.allCases.map(\.rawValue).joined(separator: ", ")
            throw ProbeError.usage("series <attribute> <day|week|month|year>\nattributes: \(names)")
        }

        let store = try HistoryStore()
        guard let device = try await store.devices().first else {
            throw ProbeError.usage("database has no devices yet; run 'collect' or 'seed' first")
        }
        let now = Date()
        // Same conversion as the write path; see `SampleRow.timestamp(at:)`.
        let from = SampleRow.timestamp(at: now.addingTimeInterval(-range.duration))
        let rows = try await store.rows(
            deviceID: device.id, from: from, to: SampleRow.timestamp(at: now)
        )
        let baseline = try await store.baselineRow(deviceID: device.id, before: from)
        let series = SeriesBuilder.build(
            rows: rows, baseline: baseline, attribute: attribute, range: range
        )

        for point in series.points {
            let fields = [
                Transfer.iso(point.start),
                String(format: "%.4f", point.delta),
                String(format: "%.4f", point.avg),
                String(format: "%.4f", point.min),
                String(format: "%.4f", point.max),
                String(point.sampleCount)
            ]
            print(fields.joined(separator: "\t"))
        }
        print("buckets=\(series.points.count)")
        print("total=\(String(format: "%.4f", series.total)) \(attribute.totalUnit)")
        print("range_delta=\(String(format: "%.4f", series.rangeDelta)) \(attribute.deltaUnit)")
        print("reset_detected=\(series.resetDetected)")
    }

    static func exportCSV(_ arguments: [String]) async throws {
        guard let path = arguments.first else { throw ProbeError.usage("export-csv <path>") }
        let store = try HistoryStore()
        try await store.exportCSV(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }

    static func exportDB(_ arguments: [String]) async throws {
        guard let path = arguments.first else { throw ProbeError.usage("export-db <path>") }
        let store = try HistoryStore()
        try await store.exportDatabase(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }

    static func importFile(_ arguments: [String]) async throws {
        guard let path = arguments.first else { throw ProbeError.usage("import <path>") }
        let store = try HistoryStore()
        let result = try await store.importFile(URL(fileURLWithPath: path))
        print("Imported \(result.insertedSamples) samples, \(result.insertedDevices) devices")
    }

    static func seed(_ arguments: [String]) async throws {
        let config = try parseSeedArguments(arguments)
        let store = try HistoryStore(url: config.url)
        let device = NVMeDevice(
            bsdName: "seed",
            model: "Seeded NVMe",
            serial: "SEED-0001",
            storageKey: "serial:SEED-0001",
            firmware: "0.0",
            capacityBytes: 500_277_792_768
        )
        let deviceID = try await store.upsertDevice(device)
        let rows = try Seeder.rows(
            days: config.days,
            intervalMinutes: config.intervalMinutes,
            endingAt: Date(),
            final: Seeder.syntheticFinal
        )
        let inserted = try await store.insert(rows: rows, deviceID: deviceID)
        print("seeded \(inserted) samples for serial=SEED-0001 over \(config.days) days")
    }

    static func parseSeedArguments(
        _ arguments: [String]
    ) throws -> (url: URL, days: Int, intervalMinutes: Int) {
        var output: URL?
        var days = 400
        var intervalMinutes = 60
        var seen: Set<String> = []
        var index = 0

        func value(after option: String) throws -> String {
            guard index + 1 < arguments.count else {
                throw ProbeError.usage("\(option) needs a value")
            }
            return arguments[index + 1]
        }

        while index < arguments.count {
            let option = arguments[index]
            guard seen.insert(option).inserted else {
                throw ProbeError.usage("duplicate argument '\(option)'")
            }
            switch option {
            case "--output":
                output = URL(fileURLWithPath: try value(after: option))
            case "--days":
                guard let value = Int(try value(after: option)) else {
                    throw ProbeError.usage("--days needs a number")
                }
                days = value
            case "--interval-minutes":
                guard let value = Int(try value(after: option)) else {
                    throw ProbeError.usage("--interval-minutes needs a number")
                }
                intervalMinutes = value
            default:
                throw ProbeError.usage("unexpected argument '\(option)'")
            }
            index += 2
        }

        guard let output else {
            throw ProbeError.usage("seed requires --output <new.sqlite>")
        }
        guard ["sqlite", "sqlite3", "db"].contains(output.pathExtension.lowercased()) else {
            throw ProbeError.usage("seed output must end in .sqlite, .sqlite3, or .db")
        }
        _ = try Seeder.sampleCount(days: days, intervalMinutes: intervalMinutes)
        for suffix in ["", "-wal", "-shm", "-journal"] {
            if FileManager.default.fileExists(atPath: output.path + suffix) {
                throw ProbeError.usage("seed output already exists")
            }
        }
        return (output, days, intervalMinutes)
    }

    static func iso(_ ts: Int?) -> String {
        guard let ts else { return "-" }
        return Transfer.iso(Date(timeIntervalSince1970: Double(ts)))
    }
}

enum ProbeError: Error, CustomStringConvertible {
    case usage(String)
    case failed(String)

    var description: String {
        switch self {
        case .usage(let text): text
        case .failed(let text): text
        }
    }
}
