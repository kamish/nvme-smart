import CNVMeSMART
import Foundation

/// One data unit = 1000 * 512 B = 512000 B (NVMe log page 02h reports 512-byte
/// units in thousands, rounded up), so decimal TB = units * 512000 / 10^12.
public let gbPerDataUnit = 5.12e-4
public let tbPerDataUnit = 5.12e-7

/// A single read of the NVMe SMART/Health log page.
public struct SMARTSnapshot: Sendable, Equatable {
    public var timestamp: Date
    public var criticalWarning: UInt8
    public var temperatureKelvin: UInt16
    public var availableSpare: UInt8
    public var availableSpareThreshold: UInt8
    public var percentageUsed: UInt8
    public var dataUnitsRead: UInt128
    public var dataUnitsWritten: UInt128
    public var hostReadCommands: UInt128
    public var hostWriteCommands: UInt128
    public var controllerBusyTime: UInt128
    public var powerCycles: UInt128
    public var powerOnHours: UInt128
    public var unsafeShutdowns: UInt128
    public var mediaErrors: UInt128
    public var errorLogEntries: UInt128

    public var temperatureCelsius: Int { Int(temperatureKelvin) - 273 }
    public var writtenTB: Double { Double(dataUnitsWritten) * tbPerDataUnit }
    public var readTB: Double { Double(dataUnitsRead) * tbPerDataUnit }
}

public enum SMARTError: Error, Sendable, CustomStringConvertible {
    case noDevice(String)
    case plugin(UInt32)
    case interface(UInt32)
    case read(UInt32)
    case unknown(Int32)

    public var description: String {
        switch self {
        case .noDevice(let bsd): "No NVMe SMART device (\(bsd))"
        case .plugin(let code): "SMART plugin unavailable (IOReturn 0x\(String(code, radix: 16)))"
        case .interface(let code): "SMART interface unavailable (IOReturn 0x\(String(code, radix: 16)))"
        case .read(let code): "SMART read failed (IOReturn 0x\(String(code, radix: 16)))"
        case .unknown(let status): "SMART read failed with unexpected status \(status)"
        }
    }
}

public enum SMARTReader {
    /// Reads the SMART log page for a whole-disk BSD name (e.g. "disk0").
    /// Safe to call off the main actor; touches only IOKit.
    public static func read(bsdName: String, now: Date = Date()) throws -> SMARTSnapshot {
        var raw = nvme_smart_snapshot_t()
        var ioReturn: UInt32 = 0
        let rc = nvme_smart_read(bsdName, &raw, &ioReturn)

        switch rc {
        case NVME_SMART_OK: break
        case NVME_SMART_ERR_NO_DEVICE: throw SMARTError.noDevice(bsdName)
        case NVME_SMART_ERR_PLUGIN: throw SMARTError.plugin(ioReturn)
        case NVME_SMART_ERR_INTERFACE: throw SMARTError.interface(ioReturn)
        case NVME_SMART_ERR_READ: throw SMARTError.read(ioReturn)
        default: throw SMARTError.unknown(rc)
        }

        return SMARTSnapshot(
            timestamp: now,
            criticalWarning: raw.critical_warning,
            temperatureKelvin: raw.temperature_kelvin,
            availableSpare: raw.available_spare,
            availableSpareThreshold: raw.available_spare_threshold,
            percentageUsed: raw.percentage_used,
            dataUnitsRead: u128(raw.data_units_read),
            dataUnitsWritten: u128(raw.data_units_written),
            hostReadCommands: u128(raw.host_read_commands),
            hostWriteCommands: u128(raw.host_write_commands),
            controllerBusyTime: u128(raw.controller_busy_time),
            powerCycles: u128(raw.power_cycles),
            powerOnHours: u128(raw.power_on_hours),
            unsafeShutdowns: u128(raw.unsafe_shutdowns),
            mediaErrors: u128(raw.media_errors),
            errorLogEntries: u128(raw.error_log_entries)
        )
    }

    /// The C `uint64_t[2]` fields arrive as a fixed-size tuple: (low, high).
    private static func u128(_ pair: (UInt64, UInt64)) -> UInt128 {
        UInt128(pair.1) << 64 | UInt128(pair.0)
    }
}
