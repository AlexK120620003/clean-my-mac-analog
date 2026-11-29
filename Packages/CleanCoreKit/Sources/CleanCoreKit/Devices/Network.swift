import Foundation

/// Cumulative bytes through one interface since it came up (64-bit `if_data64` counters).
public struct NetworkCounters: Sendable, Equatable {
    public var received: UInt64
    public var sent: UInt64

    public init(received: UInt64, sent: UInt64) {
        self.received = received
        self.sent = sent
    }
}

/// Download and upload speed, bytes per second.
public struct NetworkRates: Sendable, Equatable {
    public var down: Double
    public var up: Double

    public init(down: Double, up: Double) {
        self.down = down
        self.up = up
    }

    public static let zero = NetworkRates(down: 0, up: 0)

    /// Speed between two readings keyed by interface name. Only interfaces that count toward
    /// the total (see `NetworkInterfaceFilter`) and exist in both readings are summed, so an
    /// interface that appears, disappears or resets its counters never produces a spike.
    public static func between(_ old: [String: NetworkCounters], _ new: [String: NetworkCounters], seconds: Double) -> NetworkRates {
        guard seconds > 0 else { return .zero }
        var down: UInt64 = 0
        var up: UInt64 = 0
        for (name, now) in new where NetworkInterfaceFilter.countsTowardTotal(name) {
            guard let before = old[name] else { continue }
            if now.received >= before.received { down &+= now.received - before.received }
            if now.sent >= before.sent { up &+= now.sent - before.sent }
        }
        return NetworkRates(down: Double(down) / seconds, up: Double(up) / seconds)
    }
}

/// Which interfaces make up "this Mac's traffic".
public enum NetworkInterfaceFilter {
    /// Physical links only: Wi-Fi and Ethernet are `en*`, cellular is `pdp_ip*`. Loopback,
    /// VPN tunnels (`utun`, `ipsec`), AirDrop (`awdl`, `llw`), bridges and the like are left out
    /// because their traffic is either local or already counted on the physical link.
    public static func countsTowardTotal(_ name: String) -> Bool {
        name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }
}

/// The interface macOS currently routes through.
public struct NetworkInterfaceInfo: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case wifi, ethernet, cellular, other
    }

    /// BSD name, "en0".
    public var name: String
    public var kind: Kind
    /// "Wi-Fi", "Thunderbolt Ethernet", "USB 10/100/1G/2.5G LAN".
    public var displayName: String
    public var ipv4: String?

    public init(name: String, kind: Kind, displayName: String, ipv4: String? = nil) {
        self.name = name
        self.kind = kind
        self.displayName = displayName
        self.ipv4 = ipv4
    }

    /// "Wi-Fi · en0", the network card's caption in the mockup.
    public var caption: String { "\(displayName) · \(name)" }

    /// Maps SystemConfiguration interface types (`kSCNetworkInterfaceType*`).
    public static func kind(forSystemConfigurationType type: String?) -> Kind {
        switch type {
        case "IEEE80211": .wifi
        case "Ethernet": .ethernet
        case "WWAN": .cellular
        default: .other
        }
    }
}

/// One network reading for the Monitor.
public struct NetworkSnapshot: Sendable, Equatable {
    public var date: Date
    public var rates: NetworkRates
    /// nil when offline.
    public var primary: NetworkInterfaceInfo?
    /// Totals since the interfaces came up, summed like `NetworkRates`.
    public var totalReceived: UInt64
    public var totalSent: UInt64

    public init(date: Date, rates: NetworkRates, primary: NetworkInterfaceInfo?, totalReceived: UInt64 = 0, totalSent: UInt64 = 0) {
        self.date = date
        self.rates = rates
        self.primary = primary
        self.totalReceived = totalReceived
        self.totalSent = totalSent
    }

    public static func totals(_ counters: [String: NetworkCounters]) -> (received: UInt64, sent: UInt64) {
        counters.filter { NetworkInterfaceFilter.countsTowardTotal($0.key) }.values
            .reduce((UInt64(0), UInt64(0))) { ($0.0 &+ $1.received, $0.1 &+ $1.sent) }
    }
}
