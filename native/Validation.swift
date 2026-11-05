import Foundation
import CoreFoundation

/// Validate at the trust boundary too: socket clients need not use the CLI.
struct Validation {
    static let specs: [String: [String: Any]] = {
        let data = try! Data(contentsOf: root.appendingPathComponent("lib/protocol.json"))
        return (try! JSONSerialization.jsonObject(with: data) as! [String: Any])["ops"] as! [String: [String: Any]]
    }()

    static func error(_ op: [String: Any]) -> String? {
        guard let name = op["op"] as? String, let fields = specs[name], fields["@cli"] == nil else {
            return "unknown native operation"
        }
        let allowed = Set(fields.keys.filter { !$0.hasPrefix("@") }).union(["op", "timeout"])
        if let key = op.keys.sorted().first(where: { !allowed.contains($0) }) { return "unknown field: \(key)" }
        for (key, raw) in fields where !key.hasPrefix("@") {
            guard let spec = raw as? String else { continue }
            guard let value = op[key] else {
                if !spec.hasSuffix("?") { return "\(name): `\(key)` is required" }
                continue
            }
            let type = spec.hasSuffix("?") ? String(spec.dropLast()) : spec
            let valid: Bool
            switch type {
            case "string": valid = value is String
            case "boolean": valid = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
            case "strings": valid = (value as? [String]).map { $0.count <= 100 } ?? false
            case "number": valid = number(value) != nil
            case "keys":
                if let s = value as? String { valid = !s.isEmpty }
                else if let a = value as? [String] { valid = !a.isEmpty && a.allSatisfy { !$0.isEmpty } }
                else { valid = false }
            case "events": valid = value is [[String: Any]]
            default: valid = (value as? String).map { type.split(separator: "|").contains(Substring($0)) } ?? false
            }
            if !valid { return "\(name): invalid `\(key)` (expected \(type))" }
        }
        if let requires = fields["@requires"] as? [String: [String: [String]]] {
            for (key, choices) in requires {
                for required in choices[op[key] as? String ?? ""] ?? [] where op[required] == nil {
                    return "\(name): `\(required)` is required"
                }
            }
        }
        if let timeout = op["timeout"], !inRange(timeout, 0.05...120) { return "timeout must be 0.05...120 seconds" }
        for key in ["width", "height"] {
            if let value = op[key], !inRange(value, 80...4096) { return "\(key) must be 80...4096 CSS pixels" }
        }
        for key in ["depth", "nodes", "from"] {
            if let value = op[key], let n = number(value), (n < 0 || n.rounded() != n || n > 1_000_000) {
                return "\(key) must be a nonnegative integer at most 1000000"
            }
        }
        if let profile = op["profile"] as? String, profile.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) == nil { return "invalid profile name" }
        if let owner = op["owner"] as? String, owner.range(of: "^[A-Za-z0-9_.:-]{1,128}$", options: .regularExpression) == nil { return "invalid owner" }
        if let events = op["events"] as? [[String: Any]] {
            if events.count > 1000 { return "at most 1000 input events" }
            for event in events {
                for key in ["x", "y", "dx", "dy"] {
                    if let value = event[key], !inRange(value, -1_000_000...1_000_000) { return "input \(key) must be a finite coordinate within +/-1000000" }
                }
            }
        }
        if name == "wait", op["state"] != nil && op["selector"] == nil { return "wait state requires selector" }
        return nil
    }

    private static func number(_ value: Any) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }
    private static func inRange(_ value: Any, _ range: ClosedRange<Double>) -> Bool {
        number(value).map { range.contains($0) } ?? false
    }
}
