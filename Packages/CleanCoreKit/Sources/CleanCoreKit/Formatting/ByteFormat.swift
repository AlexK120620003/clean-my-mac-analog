import Foundation

/// Sizes in decimal units, like Finder ("1.2 GB"). APFS sizes are estimates, so the UI
/// prefixes them with "about" until a measured number is available.
public enum ByteFormat {
    public static func string(_ bytes: Int64) -> String {
        let b = Double(bytes)
        switch abs(b) {
        case 1e12...: return trim(b / 1e12) + " TB"
        case 1e9...: return trim(b / 1e9) + " GB"
        case 1e6...: return "\(Int((b / 1e6).rounded())) MB"
        case 1e3...: return "\(Int((b / 1e3).rounded())) KB"
        default: return "\(bytes) bytes"
        }
    }

    public static func about(_ bytes: Int64) -> String { "about " + string(bytes) }

    /// Throughput for the Monitor ("2.4 MB/s", "180 KB/s").
    public static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1e6 { return trim(bytesPerSecond / 1e6) + " MB/s" }
        return "\(Int((bytesPerSecond / 1e3).rounded())) KB/s"
    }

    /// One decimal, dropping ".0" for values >= 100 ("103 GB", "9.6 GB").
    private static func trim(_ v: Double) -> String {
        if v >= 100 { return "\(Int(v.rounded()))" }
        let s = String(format: "%.1f", v)
        return s.hasSuffix(".0") && v >= 10 ? String(s.dropLast(2)) : s
    }
}

public enum CountFormat {
    public static func items(_ n: Int) -> String {
        "\(grouped(n)) \(n == 1 ? "item" : "items")"
    }

    public static func grouped(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

public enum PathFormat {
    /// "/Users/alex/Library" -> "~/Library".
    public static func abbreviated(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Middle truncation for monospaced progress paths.
    public static func middleTruncated(_ s: String, max n: Int) -> String {
        guard s.count > n, n > 4 else { return s }
        let head = Int(Double(n) * 0.45)
        let tail = n - head - 1
        return String(s.prefix(head)) + "…" + String(s.suffix(tail))
    }
}
