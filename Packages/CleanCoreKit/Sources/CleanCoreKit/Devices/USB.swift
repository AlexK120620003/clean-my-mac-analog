import Foundation

/// A device plugged into a USB or Thunderbolt port, from `system_profiler -json`.
public struct USBDevice: Sendable, Equatable, Identifiable {
    public var name: String
    public var manufacturer: String?
    public var id: String { name + "|" + (manufacturer ?? "") }

    public init(name: String, manufacturer: String? = nil) {
        self.name = name
        self.manufacturer = manufacturer
    }
}

public enum USBProfileParser {
    /// Data types to ask for. macOS 15 renamed the USB section; older systems only know the first.
    public static let dataTypes = ["SPUSBDataType", "SPUSBHostDataType"]

    /// Parses the JSON of `system_profiler SPUSBDataType -json` or `SPUSBHostDataType -json`.
    /// Top-level entries are buses and are skipped; hubs are skipped but their children kept;
    /// storage devices (they have "Media") are left to the external drives list.
    public static func parse(_ data: Data) -> [USBDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var result: [USBDevice] = []
        for key in dataTypes {
            for bus in root[key] as? [[String: Any]] ?? [] {
                collect(bus["_items"], into: &result)
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }

    private static func collect(_ items: Any?, into result: inout [USBDevice]) {
        for item in items as? [[String: Any]] ?? [] {
            let name = (item["_name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            let isHub = name.lowercased().contains("hub")
            let isStorage = item["Media"] != nil || item["volumes"] != nil
            if !name.isEmpty, !isHub, !isStorage {
                let maker = (item["manufacturer"] as? String) ?? (item["USBDeviceKeyVendorName"] as? String)
                result.append(USBDevice(name: name, manufacturer: maker?.trimmingCharacters(in: .whitespaces)))
            }
            collect(item["_items"], into: &result)
        }
    }
}
