import Foundation

/// Power use of one process as `top` reports it in its POWER column. It is the same kind of
/// relative number as Activity Monitor's Energy Impact (not watts), per process rather than per app.
public struct EnergyReading: Sendable, Equatable, Identifiable {
    public var pid: Int32
    public var command: String
    public var power: Double

    public init(pid: Int32, command: String, power: Double) {
        self.pid = pid
        self.command = command
        self.power = power
    }

    public var id: Int32 { pid }
}

public enum TopPowerParser {
    /// Arguments for `/usr/bin/top`: two samples one second apart (the first sample has no
    /// rates yet), sorted by power, command last because it can contain spaces.
    public static let arguments = ["-l", "2", "-s", "1", "-n", "12", "-o", "power", "-stats", "pid,power,command"]

    /// Parses the output of `top` with `arguments`: the rows after the last "PID" header line.
    /// Rows with zero power are dropped, the rest come back largest first.
    public static func parse(_ output: String) -> [EnergyReading] {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        guard let header = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("PID") }) else { return [] }
        var result: [EnergyReading] = []
        for line in lines[(header + 1)...] {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), let power = Double(parts[1]) else { continue }
            let command = parts[2].trimmingCharacters(in: .whitespaces)
            guard power > 0, !command.isEmpty else { continue }
            result.append(EnergyReading(pid: pid, command: command, power: power))
        }
        return result.sorted { $0.power > $1.power }
    }
}
