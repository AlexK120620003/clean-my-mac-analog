import Foundation

// WP8: saved (preferred) Wi-Fi networks through `networksetup`. Listing runs as the user,
// removing needs administrator rights (PLAN.md 2.8).

public struct WiFiNetwork: Sendable, Hashable, Identifiable {
    public let ssid: String
    /// The network the Mac is on right now, when macOS tells us.
    public let isCurrent: Bool

    public init(ssid: String, isCurrent: Bool) {
        self.ssid = ssid
        self.isCurrent = isCurrent
    }

    public var id: String { ssid }
}

public struct WiFiListing: Sendable {
    /// "en0". nil when the Mac has no Wi-Fi hardware.
    public let device: String?
    public let networks: [WiFiNetwork]
    /// Why the list could not be read.
    public let error: String?

    public init(device: String?, networks: [WiFiNetwork], error: String?) {
        self.device = device
        self.networks = networks
        self.error = error
    }
}

public struct WiFiRemovalOutcome: Sendable {
    public let removed: [String]
    /// Exact commands, for the dry-run toast.
    public let commands: [String]
    public let dryRun: Bool
}

public enum WiFiError: Error, Equatable, LocalizedError {
    case noWiFiDevice
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .noWiFiDevice: "This Mac has no Wi-Fi interface."
        case .cancelled: "Cancelled at the password prompt."
        case let .failed(message): message
        }
    }
}

public struct WiFiNetworks: Sendable {
    public static let networksetupPath = "/usr/sbin/networksetup"

    public let processRunner: ProcessRunning
    public let privileged: PrivilegedRunner
    public let log: OperationLogging?
    public let clock: @Sendable () -> Date

    public init(processRunner: ProcessRunning, privileged: PrivilegedRunner, log: OperationLogging?, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.processRunner = processRunner
        self.privileged = privileged
        self.log = log
        self.clock = clock
    }

    public func listing() async -> WiFiListing {
        guard let ports = try? await processRunner.run(Self.networksetupPath, ["-listallhardwareports"]),
              let device = Self.wifiDevice(fromHardwarePorts: ports.output) else {
            return WiFiListing(device: nil, networks: [], error: "No Wi-Fi interface found.")
        }
        let current = (try? await processRunner.run(Self.networksetupPath, ["-getairportnetwork", device])).flatMap { Self.currentNetwork($0.output) }
        do {
            let result = try await processRunner.run(Self.networksetupPath, ["-listpreferredwirelessnetworks", device])
            guard result.status == 0, let names = Self.preferredNetworks(result.output) else {
                let message = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                return WiFiListing(device: device, networks: [], error: message.isEmpty ? "networksetup could not list saved networks." : message)
            }
            return WiFiListing(device: device, networks: names.map { WiFiNetwork(ssid: $0, isCurrent: $0 == current) }, error: nil)
        } catch {
            return WiFiListing(device: device, networks: [], error: String(describing: error))
        }
    }

    /// Forgets the networks in one batch (one password prompt). Dry run only logs.
    public func remove(_ ssids: [String], device: String, dryRun: Bool) async throws -> WiFiRemovalOutcome {
        let commands: [PrivilegedCommand]
        do {
            commands = try ssids.map { try PrivilegedCommand.removePreferredWirelessNetwork(device: device, ssid: $0) }
        } catch {
            throw WiFiError.failed((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
        let lines = ssids.map { "wifi: \($0)" }
        if dryRun {
            PrivacyLog.append(to: log, date: clock(), dryRun: true, succeeded: lines, failed: [])
            return WiFiRemovalOutcome(removed: ssids, commands: commands.map(\.description), dryRun: true)
        }
        do {
            let prompt = ssids.count == 1 ? "CleanAnalog wants to forget the Wi-Fi network \(ssids[0])."
                : "CleanAnalog wants to forget \(ssids.count) Wi-Fi networks."
            _ = try await privileged.run(commands, prompt: prompt)
        } catch PrivilegedRunnerError.cancelled {
            throw WiFiError.cancelled
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            PrivacyLog.append(to: log, date: clock(), dryRun: false, succeeded: [], failed: lines.map { ($0, message) })
            throw WiFiError.failed(message)
        }
        PrivacyLog.append(to: log, date: clock(), dryRun: false, succeeded: lines, failed: [])
        return WiFiRemovalOutcome(removed: ssids, commands: commands.map(\.description), dryRun: false)
    }

    // MARK: Parsing `networksetup` output

    /// From `-listallhardwareports`: the device of the "Wi-Fi" (older: "AirPort") port.
    public static func wifiDevice(fromHardwarePorts output: String) -> String? {
        var port: String?
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("Hardware Port:") {
                port = text.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces)
            } else if text.hasPrefix("Device:"), port == "Wi-Fi" || port == "AirPort" {
                let device = text.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
                return isValidDevice(device) ? device : nil
            }
        }
        return nil
    }

    /// From `-listpreferredwirelessnetworks en0`: a header line, then one tab-indented name per
    /// line. nil when the output is not a listing (an error message).
    public static func preferredNetworks(_ output: String) -> [String]? {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard let header = lines.first, header.hasPrefix("Preferred networks on") else { return nil }
        return lines.dropFirst().compactMap { line in
            guard line.hasPrefix("\t") else { return nil }
            let name = String(line.dropFirst())
            return name.isEmpty ? nil : name
        }
    }

    /// From `-getairportnetwork en0`: "Current Wi-Fi Network: Home-5G". Newer macOS versions
    /// may hide the name, in which case nothing is marked as current.
    public static func currentNetwork(_ output: String) -> String? {
        let prefixes = ["Current Wi-Fi Network: ", "Current AirPort Network: "]
        for line in output.split(whereSeparator: \.isNewline) {
            for prefix in prefixes where line.hasPrefix(prefix) {
                let name = String(line.dropFirst(prefix.count))
                return name.isEmpty ? nil : name
            }
        }
        return nil
    }

    // MARK: Validation (shared with the privileged command factory)

    /// "en0" ... "en999".
    public static func isValidDevice(_ device: String) -> Bool {
        guard device.hasPrefix("en") else { return false }
        let number = device.dropFirst(2)
        return !number.isEmpty && number.count <= 3 && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// 1...32 bytes of UTF-8 (802.11 limit), no control characters.
    public static func isValidSSID(_ ssid: String) -> Bool {
        let bytes = ssid.utf8.count
        guard bytes >= 1, bytes <= 32 else { return false }
        return !ssid.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}
