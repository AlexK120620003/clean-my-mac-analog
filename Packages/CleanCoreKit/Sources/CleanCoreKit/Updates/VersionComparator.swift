import Foundation

/// Compares app version strings the way Sparkle's `SUStandardVersionComparator` does:
/// the string is split into number, text and separator runs, numbers compare numerically,
/// "1.0b1" is older than "1.0", "1.0.1" is newer than "1.0".
///
/// One deliberate difference: extra zero components are ignored, so "4.50" and "4.50.0"
/// are equal. Homebrew and the bundle often disagree on that, and a false "update available"
/// is worse than a missed one.
public enum VersionComparator {
    enum Part: Equatable {
        case number(UInt64)
        case text(String)
        case separator
    }

    /// Negative when `lhs` is older, zero when equal, positive when `lhs` is newer.
    public static func compare(_ lhs: String, _ rhs: String) -> Int {
        let a = parts(of: lhs)
        let b = parts(of: rhs)
        for (x, y) in zip(a, b) {
            switch (x, y) {
            case let (.number(n), .number(m)):
                if n != m { return n < m ? -1 : 1 }
            case let (.text(s), .text(t)):
                if s != t { return s < t ? -1 : 1 }
            case (.separator, .separator):
                continue
            // Different kinds at the same position: a number beats text ("1.0.1" > "1.0b1"),
            // and anything but text beats a separator.
            case (.text, _):
                return -1
            case (_, .text):
                return 1
            case (.number, .separator):
                return 1
            case (.separator, .number):
                return -1
            }
        }
        if a.count == b.count { return 0 }
        // What the longer one adds decides: only zeros means equal ("4.50" == "4.50.0"),
        // text means a pre-release of the shorter one ("1.0b1" < "1.0"), a number means newer.
        let longerIsLHS = a.count > b.count
        let extra = longerIsLHS ? a[b.count...] : b[a.count...]
        let decisive = extra.first { $0 != .separator && $0 != .number(0) }
        switch decisive {
        case nil: return 0
        case .text?: return longerIsLHS ? -1 : 1
        default: return longerIsLHS ? 1 : -1
        }
    }

    public static func isNewer(_ candidate: String, than installed: String) -> Bool {
        compare(candidate, installed) > 0
    }

    static func parts(of version: String) -> [Part] {
        var trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first, first == "v" || first == "V", trimmed.dropFirst().first?.isNumber == true {
            trimmed.removeFirst()
        }
        var result: [Part] = []
        var buffer = ""
        var bufferIsNumber = false
        func flush() {
            guard !buffer.isEmpty else { return }
            if bufferIsNumber {
                // Absurdly long digit runs (hashes) fall back to text so they cannot overflow.
                result.append(UInt64(buffer).map(Part.number) ?? .text(buffer))
            } else {
                result.append(.text(buffer.lowercased()))
            }
            buffer = ""
        }
        for ch in trimmed {
            if ch == "." || ch == "-" || ch == "_" || ch == "+" || ch == " " || ch == "," {
                flush()
                if result.last != .separator { result.append(.separator) }
            } else if ch.isASCII && ch.isNumber {
                if !bufferIsNumber { flush() }
                bufferIsNumber = true
                buffer.append(ch)
            } else {
                if bufferIsNumber { flush() }
                bufferIsNumber = false
                buffer.append(ch)
            }
        }
        flush()
        while result.last == .separator { result.removeLast() }
        return result
    }

    /// Homebrew cask versions often carry a build after a comma ("4.50.0,209931"). The part
    /// before the comma is the version users see. "latest" means the cask has no version.
    public static func caskDisplayVersion(_ version: String) -> String? {
        let head = version.split(separator: ",", maxSplits: 1).first.map(String.init) ?? version
        let trimmed = head.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed == "latest" ? nil : trimmed
    }
}
