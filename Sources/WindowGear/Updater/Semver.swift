import Foundation

enum Semver {
    private struct Parsed {
        let major: Int
        let minor: Int
        let patch: Int
        let pre: [String]
    }

    static func normalizeVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parse(_ raw: String) -> Parsed? {
        var s = normalizeVersion(raw)
        guard !s.isEmpty else { return nil }

        // Strip +build metadata per SemVer 2.0.0
        if let plusIdx = s.firstIndex(of: "+") {
            s = String(s[..<plusIdx])
        }

        var prePart = ""
        if let dashIdx = s.firstIndex(of: "-") {
            prePart = String(s[s.index(after: dashIdx)...])
            s = String(s[..<dashIdx])
            if prePart.isEmpty {
                return nil
            }
        }

        let nums = s.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard nums.count >= 2, nums.count <= 3 else { return nil }

        var vals = [0, 0, 0]
        for (idx, part) in nums.enumerated() {
            guard !part.isEmpty, let n = Int(part), n >= 0 else { return nil }
            vals[idx] = n
        }

        var pre: [String] = []
        if !prePart.isEmpty {
            pre = prePart.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            if pre.contains(where: \.isEmpty) {
                return nil
            }
        }

        return Parsed(major: vals[0], minor: vals[1], patch: vals[2], pre: pre)
    }

    /// Compares two semantic version strings (with or without leading "v").
    /// Returns `-1` if `a < b`, `0` if `a == b`, `+1` if `a > b`, or `nil` if either string is invalid.
    static func compare(_ a: String, _ b: String) -> Int? {
        guard let va = parse(a), let vb = parse(b) else { return nil }

        if va.major != vb.major { return va.major < vb.major ? -1 : 1 }
        if va.minor != vb.minor { return va.minor < vb.minor ? -1 : 1 }
        if va.patch != vb.patch { return va.patch < vb.patch ? -1 : 1 }

        // Normal release has higher precedence than a pre-release: 1.0.0 > 1.0.0-rc.1
        if va.pre.isEmpty && vb.pre.isEmpty { return 0 }
        if va.pre.isEmpty { return 1 }
        if vb.pre.isEmpty { return -1 }

        let limit = min(va.pre.count, vb.pre.count)
        for i in 0..<limit {
            let ta = va.pre[i]
            let tb = vb.pre[i]
            if ta == tb { continue }

            let na = Int(ta)
            let nb = Int(tb)
            if let na, let nb {
                return na < nb ? -1 : 1
            }
            if na != nil {
                // Numeric pre-release identifiers always have lower precedence than non-numeric identifiers
                return -1
            }
            if nb != nil {
                return 1
            }
            return ta < tb ? -1 : 1
        }

        if va.pre.count == vb.pre.count { return 0 }
        return va.pre.count < vb.pre.count ? -1 : 1
    }

    static func isNewerVersion(current: String, candidate: String) -> Bool {
        guard let cmp = compare(current, candidate) else { return false }
        return cmp < 0
    }
}
