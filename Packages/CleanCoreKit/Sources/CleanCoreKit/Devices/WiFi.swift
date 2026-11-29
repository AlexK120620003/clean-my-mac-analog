import Foundation

/// The Wi-Fi link as CoreWLAN describes it, for the Network panel header.
public struct WiFiDetails: Sendable, Equatable {
    public enum Security: String, Sendable, Equatable {
        case open, wep, wpaPersonal, wpa2Personal, wpa3Personal, wpaEnterprise, wpa2Enterprise, wpa3Enterprise, other

        public var title: String {
            switch self {
            case .open: "Open network"
            case .wep: "WEP"
            case .wpaPersonal: "WPA Personal"
            case .wpa2Personal: "WPA2 Personal"
            case .wpa3Personal: "WPA3 Personal"
            case .wpaEnterprise: "WPA Enterprise"
            case .wpa2Enterprise: "WPA2 Enterprise"
            case .wpa3Enterprise: "WPA3 Enterprise"
            case .other: "Secured"
            }
        }

        /// Open and WEP networks are worth a caution tone.
        public var isWeak: Bool { self == .open || self == .wep }
    }

    /// nil when macOS hides the name (no Location Services permission).
    public var ssid: String?
    public var security: Security?
    /// "2.4 GHz", "5 GHz", "6 GHz".
    public var band: String?
    /// Signal strength in dBm.
    public var rssi: Int?
    /// Current transmit rate in Mbps.
    public var transmitRate: Double?

    public init(ssid: String? = nil, security: Security? = nil, band: String? = nil, rssi: Int? = nil, transmitRate: Double? = nil) {
        self.ssid = ssid
        self.security = security
        self.band = band
        self.rssi = rssi
        self.transmitRate = transmitRate
    }

    /// "Excellent", "Good", "Fair", "Weak" from the RSSI, using the usual dBm bands.
    public var signalTitle: String? {
        guard let rssi else { return nil }
        switch rssi {
        case (-55)...: return "Excellent"
        case (-67)...: return "Good"
        case (-75)...: return "Fair"
        default: return "Weak"
        }
    }
}

/// Addresses for the Network panel's detail rows.
public struct NetworkAddresses: Sendable, Equatable {
    public var localIPv4: String?
    public var router: String?

    public init(localIPv4: String? = nil, router: String? = nil) {
        self.localIPv4 = localIPv4
        self.router = router
    }
}
