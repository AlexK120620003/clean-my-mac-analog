import CleanCoreKit
import Darwin
import Foundation
import SystemConfiguration

/// Network throughput from the routing socket's interface list (`NET_RT_IFLIST2`, 64-bit
/// counters that do not wrap at 4 GB like `getifaddrs`), plus the primary interface from
/// SystemConfiguration. No privileges needed.
public struct MacNetworkStats: NetworkStatsService {
    public init() {}

    public func snapshots(interval: Duration) -> AsyncStream<NetworkSnapshot> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task.detached(priority: .utility) {
                var sampler = NetworkSampler()
                _ = sampler.sample()
                try? await Task.sleep(for: .milliseconds(250))
                while !Task.isCancelled {
                    continuation.yield(sampler.sample())
                    try? await Task.sleep(for: interval)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Keeps the previous counters between samples. Used from one task only.
struct NetworkSampler {
    private var previous: (counters: [String: NetworkCounters], time: Double)?
    private var interfaces = InterfaceNames()
    private var primaryCheckedAt: Double = -.infinity
    private var primary: NetworkInterfaceInfo?

    mutating func sample() -> NetworkSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        let counters = Self.counters()
        var rates = NetworkRates.zero
        if let previous {
            rates = NetworkRates.between(previous.counters, counters, seconds: now - previous.time)
        }
        previous = (counters, now)

        // The primary interface rarely changes; look it up every 5 s.
        if now - primaryCheckedAt >= 5 {
            primaryCheckedAt = now
            primary = Self.primaryInterfaceName().map { name in
                let (kind, display) = interfaces.describe(name)
                return NetworkInterfaceInfo(name: name, kind: kind, displayName: display, ipv4: Self.ipv4Address(of: name))
            }
        }
        let totals = NetworkSnapshot.totals(counters)
        return NetworkSnapshot(date: Date(), rates: rates, primary: primary,
                               totalReceived: totals.received, totalSent: totals.sent)
    }

    /// Byte counters of every interface, keyed by BSD name.
    static func counters() -> [String: NetworkCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        // Interfaces can appear between the two calls; leave some room.
        length += 4096
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return [:] }

        var result: [String: NetworkCounters] = [:]
        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            let headerSize = MemoryLayout<if_msghdr>.size
            while offset + headerSize <= length {
                let header = base.advanced(by: offset).loadUnaligned(as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = base.advanced(by: offset).loadUnaligned(as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(message.ifm_index), &name) != nil {
                        result[String(nullTerminated: name)] = NetworkCounters(
                            received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes)
                    }
                }
                offset += messageLength
            }
        }
        return result
    }

    /// BSD name of the interface carrying the default IPv4 (else IPv6) route.
    static func primaryInterfaceName() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "CleanAnalog" as CFString, nil, nil) else { return nil }
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
               let name = value["PrimaryInterface"] as? String {
                return name
            }
        }
        return nil
    }

    static func ipv4Address(of interface: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: item.ifa_name) == interface else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(nullTerminated: host)
            }
        }
        return nil
    }
}

/// BSD name to SystemConfiguration type and display name ("en0" -> Wi-Fi). Refreshed when an
/// unknown name shows up (a USB adapter was plugged in).
struct InterfaceNames {
    private var map: [String: (NetworkInterfaceInfo.Kind, String)] = [:]

    mutating func describe(_ name: String) -> (NetworkInterfaceInfo.Kind, String) {
        if map[name] == nil { reload() }
        return map[name] ?? (name.hasPrefix("pdp_ip") ? .cellular : .other, name)
    }

    private mutating func reload() {
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return }
        for interface in all {
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
            let type = SCNetworkInterfaceGetInterfaceType(interface) as String?
            let display = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? ?? bsd
            map[bsd] = (NetworkInterfaceInfo.kind(forSystemConfigurationType: type), display)
        }
    }
}
