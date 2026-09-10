import Darwin
import Foundation
import IOKit

public struct NVMeDevice: Sendable, Hashable, Identifiable {
    public let bsdName: String
    public let model: String
    public let serial: String?
    public let storageKey: String
    public let firmware: String
    public let capacityBytes: Int64

    public var id: String { storageKey }

    public init(
        bsdName: String,
        model: String,
        serial: String?,
        storageKey: String,
        firmware: String,
        capacityBytes: Int64
    ) {
        self.bsdName = bsdName
        self.model = model
        self.serial = serial
        self.storageKey = storageKey
        self.firmware = firmware
        self.capacityBytes = capacityBytes
    }
}

public enum DeviceLocator {
    /// Finds every whole-disk NVMe device that exposes the SMART interface.
    ///
    /// Only whole `IOMedia` nodes whose immediate IOService parent is an
    /// `IOBlockStorageDriver` are considered: APFS synthesized disks (disk1..)
    /// are whole media too and share the same NVMe ancestor, which would
    /// otherwise produce one duplicate device per synthesized volume group.
    public static func discover() -> [NVMeDevice] {
        var found: [UInt64: NVMeDevice] = [:]

        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOMedia") else { return [] }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        while case let media = IOIteratorNext(iterator), media != 0 {
            defer { IOObjectRelease(media) }

            let whole = boolProperty(media, "Whole") == true
            let bsd = stringProperty(media, kIOBSDNameKey)
            let hasDriver = hasBlockStorageDriverParent(media)
            let smart = smartCapableAncestor(media)
            trace("media whole=\(whole) bsd=\(bsd ?? "nil") driverParent=\(hasDriver) smart=\(smart != nil)")
            guard whole, let bsdName = bsd, hasDriver, let smartNode = smart else {
                if let smart { IOObjectRelease(smart) }
                continue
            }
            defer { IOObjectRelease(smartNode) }

            var entryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(smartNode, &entryID) == KERN_SUCCESS else { continue }

            // Keep the lowest BSD name when several media map to one controller.
            if let existing = found[entryID], existing.bsdName <= bsdName { continue }

            let capacity = int64Property(media, "Size") ?? 0
            let model = nonEmpty(searchedString(smartNode, "Model Number")) ?? "Unknown NVMe"
            let firmware = nonEmpty(searchedString(smartNode, "Firmware Revision")) ?? ""
            let serial = nonEmpty(searchedString(smartNode, "Serial Number"))
            let storageKey = serial.map { "serial:\($0)" }
                ?? "boot:\(bootSessionID):registry:\(entryID)"

            found[entryID] = NVMeDevice(
                bsdName: bsdName,
                model: model,
                serial: serial,
                storageKey: storageKey,
                firmware: firmware,
                capacityBytes: capacity
            )
        }

        if found.isEmpty { return probeFallback() }
        return found.values.sorted { $0.bsdName < $1.bsdName }
    }

    /// Some Macs may not expose the IOBlockStorageDriver shape above; probe the
    /// usual BSD names directly and keep whatever answers SMART.
    private static func probeFallback() -> [NVMeDevice] {
        var byStorageKey: [String: NVMeDevice] = [:]
        for index in 0..<10 {
            let bsdName = "disk\(index)"
            guard (try? SMARTReader.read(bsdName: bsdName)) != nil else { continue }
            guard let smartNode = smartCapableAncestorOfBSDName(bsdName) else { continue }
            defer { IOObjectRelease(smartNode) }

            let model = nonEmpty(searchedString(smartNode, "Model Number")) ?? "Unknown NVMe"
            let firmware = nonEmpty(searchedString(smartNode, "Firmware Revision")) ?? ""
            // "Size" lives on the IOMedia node, not on the SMART controller.
            let capacity = mediaSize(bsdName: bsdName) ?? 0
            let serial = nonEmpty(searchedString(smartNode, "Serial Number"))
            let storageKey = serial.map { "serial:\($0)" }
                ?? "boot:\(bootSessionID):bsd:\(bsdName)"
            if let existing = byStorageKey[storageKey], existing.bsdName <= bsdName { continue }
            byStorageKey[storageKey] = NVMeDevice(
                bsdName: bsdName,
                model: model,
                serial: serial,
                storageKey: storageKey,
                firmware: firmware,
                capacityBytes: capacity
            )
        }
        return byStorageKey.values.sorted { $0.bsdName < $1.bsdName }
    }

    private static let bootSessionID: String = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else {
            return UUID().uuidString
        }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else {
            return UUID().uuidString
        }
        let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
        guard let sessionID = String(bytes: bytes[..<end], encoding: .utf8) else {
            return UUID().uuidString
        }
        return sessionID
    }()

    private static func mediaSize(bsdName: String) -> Int64? {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return nil }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        return int64Property(media, "Size")
    }

    // MARK: - Registry helpers

    private static func hasBlockStorageDriverParent(_ node: io_registry_entry_t) -> Bool {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(parent) }
        return IOObjectConformsTo(parent, "IOBlockStorageDriver") != 0
    }

    /// Walks up the IOService plane until a node advertises "NVMe SMART Capable".
    /// Returns a node the caller must release, or nil.
    private static func smartCapableAncestor(_ start: io_registry_entry_t) -> io_registry_entry_t? {
        var node = start
        IOObjectRetain(node)
        while true {
            if property(node, "NVMe SMART Capable") != nil {
                return node
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent)
            IOObjectRelease(node)
            guard kr == KERN_SUCCESS else { return nil }
            node = parent
        }
    }

    private static func smartCapableAncestorOfBSDName(_ bsdName: String) -> io_registry_entry_t? {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return nil }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        return smartCapableAncestor(media)
    }

    /// Identity keys live on the controller a few levels up, so the plain
    /// property lookup returns nil; the parent-recursive search finds them.
    private static func searchedString(_ node: io_registry_entry_t, _ key: String) -> String? {
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        guard let value = IORegistryEntrySearchCFProperty(
            node, kIOServicePlane, key as CFString, kCFAllocatorDefault, options
        ) else { return nil }
        if let text = value as? String { return text.trimmingCharacters(in: .whitespaces) }
        if let data = value as? Data {
            return String(decoding: data)
        }
        return nil
    }

    /// `IORegistryEntryCreateCFProperty` is imported as returning
    /// `Unmanaged<CFTypeRef>`, so the value must be taken (+1 retained) before
    /// any cast; casting the Unmanaged box itself silently always fails.
    private static func property(_ node: io_registry_entry_t, _ key: String) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(node, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func stringProperty(_ node: io_registry_entry_t, _ key: String) -> String? {
        property(node, key) as? String
    }

    private static func boolProperty(_ node: io_registry_entry_t, _ key: String) -> Bool? {
        property(node, key) as? Bool
    }

    private static func int64Property(_ node: io_registry_entry_t, _ key: String) -> Int64? {
        (property(node, key) as? NSNumber)?.int64Value
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    /// Set NVME_TRACE_DISCOVERY=1 to log why a node was accepted or rejected.
    private static func trace(_ message: String) {
        guard ProcessInfo.processInfo.environment["NVME_TRACE_DISCOVERY"] == "1" else { return }
        FileHandle.standardError.write(Data("discovery: \(message)\n".utf8))
    }
}

extension String {
    /// IOKit sometimes stores identity strings as NUL-padded byte blobs.
    fileprivate init(decoding data: Data) {
        let bytes = data.prefix { $0 != 0 }
        self = (String(bytes: bytes, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespaces)
    }
}
