import Foundation

/// Minimal glob support for cleanup rules: `*` and `?` inside a single path segment.
/// `**` is intentionally not supported, rules should name their roots explicitly.
public enum Glob {
    /// Shell-style wildcard match for one path component.
    public static func matches(_ name: String, pattern: String) -> Bool {
        let n = Array(name.unicodeScalars)
        let p = Array(pattern.unicodeScalars)
        var ni = 0, pi = 0
        var starP = -1, starN = 0
        while ni < n.count {
            if pi < p.count, p[pi] == "?" || p[pi] == n[ni] {
                ni += 1; pi += 1
            } else if pi < p.count, p[pi] == "*" {
                starP = pi; starN = ni; pi += 1
            } else if starP >= 0 {
                pi = starP + 1; starN += 1; ni = starN
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    public static func hasWildcard(_ s: String) -> Bool {
        s.contains("*") || s.contains("?")
    }

    /// Result of expanding a pattern against a file system.
    public struct Expansion: Sendable {
        public var matches: [URL] = []
        /// Directories we could not list because of permissions.
        public var inaccessible: [URL] = []
    }

    /// Expands an absolute pattern (tilde already expanded) segment by segment.
    /// Hidden entries are matched only when the pattern segment starts with ".".
    public static func expand(_ pattern: String, in fs: FileSystem) -> Expansion {
        var result = Expansion()
        let components = pattern.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var current: [String] = ["/"]
        for (index, component) in components.enumerated() {
            let isLast = index == components.count - 1
            var next: [String] = []
            for base in current {
                if hasWildcard(component) {
                    let baseURL = URL(fileURLWithPath: base, isDirectory: true)
                    do {
                        for child in try fs.contentsOfDirectory(at: baseURL) {
                            let name = child.lastPathComponent
                            if name.hasPrefix("."), !component.hasPrefix(".") { continue }
                            if matches(name, pattern: component) {
                                next.append(join(base, name))
                            }
                        }
                    } catch FileSystemError.permissionDenied {
                        result.inaccessible.append(baseURL)
                    } catch {
                        continue
                    }
                } else {
                    let candidate = join(base, component)
                    if isLast || fs.exists(URL(fileURLWithPath: candidate)) {
                        next.append(candidate)
                    }
                }
            }
            current = next
            if current.isEmpty { break }
        }
        result.matches = current
            .filter { fs.exists(URL(fileURLWithPath: $0)) }
            .map { URL(fileURLWithPath: $0) }
        return result
    }

    private static func join(_ base: String, _ name: String) -> String {
        base == "/" ? "/" + name : base + "/" + name
    }
}
