import Foundation

public enum TransferError: Error, Sendable, CustomStringConvertible {
    case unsupportedFormat(String)
    case missingColumn(String)
    case badRow(line: Int, detail: String)
    case backupFailed(code: Int32)
    case notReadable(String)
    case unsafeDestination(String)
    public var description: String {
        switch self {
        case .unsupportedFormat(let ext):
            "Unsupported file type '\(ext)'. Use a .sqlite database or a .csv export."
        case .missingColumn(let name): "CSV is missing the required column '\(name)'"
        case .badRow(let line, let detail): "CSV line \(line): \(detail)"
        case .backupFailed(let code): "Database copy failed (SQLite code \(code))"
        case .notReadable(let path): "Cannot read \(path)"
        case .unsafeDestination(let path): "Unsafe export destination: \(path)"
    }
}
}

struct CSVRecord {
    let fields: [String]
    let line: Int
}

struct ParsedCSVSample {
    let storageKey: String
    let serial: String?
    let model: String
    let row: SampleRow
}

struct CSVBatchDevice {
    let serial: String?
    let model: String
    var rows: [SampleRow]
}

/// Streams CSV records one at a time from a file, without loading the whole
/// file into memory. RFC 4180 quoting, CRLF/LF/CR line endings.
final class CSVRecordReader {
    private static let chunkSize = 64 * 1024

    private let handle: FileHandle
    private let path: String
    private var buffer: [UInt8] = []
    private var offset = 0
    private var reachedEOF = false
    private var physicalLine = 1
    private var previousWasCarriageReturn = false
    private var skipLineFeed = false

    // Accumulated state for the record currently being parsed; reset at the
    // start of every `nextRecord()` call.
    private var recordLine = 1
    private var fields: [String] = []
    private var field: [UInt8] = []
    private var atFieldStart = true
    private var inQuotes = false
    private var afterClosingQuote = false
    private var recordStarted = false

    init(url: URL) throws {
        path = url.path
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw TransferError.notReadable(url.path)
        }
    }

    deinit { try? handle.close() }

    func nextRecord() throws -> CSVRecord? {
        recordLine = physicalLine
        fields = []
        field = []
        atFieldStart = true
        inQuotes = false
        afterClosingQuote = false
        recordStarted = false

        while let byte = try readByte() {
            notePhysicalLine(byte)
            if skipLineFeed {
                skipLineFeed = false
                if byte == 0x0A { continue }
            }

            if inQuotes {
                consumeQuotedByte(byte)
                continue
            }
            if afterClosingQuote {
                if let record = try consumeAfterClosingQuoteByte(byte) { return record }
                continue
            }
            if let record = try consumeUnquotedByte(byte) { return record }
        }

        guard !inQuotes else {
            throw TransferError.badRow(line: recordLine, detail: "unclosed quoted field")
        }
        guard recordStarted || !fields.isEmpty || !field.isEmpty else { return nil }
        try finishField()
        return CSVRecord(fields: fields, line: recordLine)
    }

    /// Inside a quoted field: a `"` either closes the quote or, doubled,
    /// escapes a literal `"`; every other byte is copied verbatim.
    private func consumeQuotedByte(_ byte: UInt8) {
        recordStarted = true
        if byte == 0x22 {
            inQuotes = false
            afterClosingQuote = true
        } else {
            field.append(byte)
        }
    }

    /// Just after a quoted field's closing `"`: only a doubled quote, a
    /// separator or a line ending may follow.
    private func consumeAfterClosingQuoteByte(_ byte: UInt8) throws -> CSVRecord? {
        switch byte {
        case 0x22:
            field.append(byte)
            inQuotes = true
            afterClosingQuote = false
        case 0x2C:
            try finishField()
        case 0x0A:
            try finishField()
            return CSVRecord(fields: fields, line: recordLine)
        case 0x0D:
            try finishField()
            skipLineFeed = true
            return CSVRecord(fields: fields, line: recordLine)
        default:
            throw TransferError.badRow(line: recordLine, detail: "unexpected character after closing quote")
        }
        return nil
    }

    /// Outside quotes: `"` may only open a field, `,`/CR/LF end a field or
    /// record, everything else accumulates into the current field.
    private func consumeUnquotedByte(_ byte: UInt8) throws -> CSVRecord? {
        switch byte {
        case 0x22:
            guard atFieldStart else {
                throw TransferError.badRow(line: recordLine, detail: "quote inside unquoted field")
            }
            recordStarted = true
            atFieldStart = false
            inQuotes = true
        case 0x2C:
            recordStarted = true
            try finishField()
        case 0x0A:
            try finishField()
            return CSVRecord(fields: fields, line: recordLine)
        case 0x0D:
            try finishField()
            skipLineFeed = true
            return CSVRecord(fields: fields, line: recordLine)
        default:
            recordStarted = true
            atFieldStart = false
            field.append(byte)
        }
        return nil
    }

    private func finishField() throws {
        guard let decoded = String(bytes: field, encoding: .utf8) else {
            throw TransferError.badRow(line: recordLine, detail: "invalid UTF-8")
        }
        fields.append(decoded)
        field.removeAll(keepingCapacity: true)
        atFieldStart = true
        afterClosingQuote = false
    }

    private func readByte() throws -> UInt8? {
        if offset == buffer.count {
            guard !reachedEOF else { return nil }
            do {
                guard let data = try handle.read(upToCount: Self.chunkSize), !data.isEmpty else {
                    reachedEOF = true
                    return nil
                }
                buffer = Array(data)
                offset = 0
            } catch {
                throw TransferError.notReadable(path)
            }
        }
        defer { offset += 1 }
        return buffer[offset]
    }

    private func notePhysicalLine(_ byte: UInt8) {
        if byte == 0x0D {
            physicalLine += 1
            previousWasCarriageReturn = true
        } else if byte == 0x0A {
            if !previousWasCarriageReturn { physicalLine += 1 }
            previousWasCarriageReturn = false
        } else {
            previousWasCarriageReturn = false
        }
    }
}
