import Foundation

/// A loosely-typed JSON value.
///
/// The `sbx` JSON output formats for policies, logs and approvals aren't formally
/// documented, so parsers look fields up by a list of candidate names rather than
/// decoding into fixed `Codable` structs.
public enum JSONValue: Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    // MARK: Parsing

    /// Parses CLI output as JSON. Tolerates leading warning lines and NDJSON.
    public static func parse(_ text: String) -> JSONValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let v = decode(trimmed) { return v }

        // Some CLIs print a warning line before the JSON payload.
        if let idx = trimmed.firstIndex(where: { $0 == "{" || $0 == "[" }),
           let v = decode(String(trimmed[idx...])) {
            return v
        }

        // Newline-delimited JSON.
        let lines = trimmed.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let decoded = lines.compactMap { decode($0) }
        if !decoded.isEmpty, decoded.count == lines.count { return .array(decoded) }
        return nil
    }

    private static func decode(_ s: String) -> JSONValue? {
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return nil }
        return JSONValue(any: obj)
    }

    public init(any: Any) {
        switch any {
        case let s as String:
            self = .string(s)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else {
                self = .number(n.doubleValue)
            }
        case let a as [Any]:
            self = .array(a.map(JSONValue.init(any:)))
        case let d as [String: Any]:
            self = .object(d.mapValues(JSONValue.init(any:)))
        default:
            self = .null
        }
    }

    public var anyValue: Any {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? Int(n) as Any : n as Any
        case .bool(let b): return b
        case .null: return NSNull()
        case .array(let a): return a.map(\.anyValue)
        case .object(let o): return o.mapValues(\.anyValue)
        }
    }

    // MARK: Accessors

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var isScalar: Bool {
        switch self {
        case .array, .object: return false
        default: return true
        }
    }

    public var isArrayOfObjects: Bool {
        guard let a = arrayValue, !a.isEmpty else { return false }
        return a.allSatisfy { $0.objectValue != nil }
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s):
            switch s.lowercased() {
            case "true", "yes", "y", "1", "on", "required": return true
            case "false", "no", "n", "0", "off", "": return false
            default: return nil
            }
        default: return nil
        }
    }

    /// Human-readable string for scalars; arrays of scalars are comma-joined.
    /// Returns nil for objects and nulls.
    public var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .number(let n):
            if n == n.rounded() && abs(n) < 1e15 { return String(Int(n)) }
            return String(n)
        case .bool(let b): return b ? "true" : "false"
        case .null: return nil
        case .array(let a):
            let parts = a.compactMap { $0.isScalar ? $0.stringValue : nil }
            guard parts.count == a.count else { return nil }
            return parts.joined(separator: ", ")
        case .object: return nil
        }
    }

    /// Array of strings for either a JSON array of scalars or a single scalar.
    public var stringList: [String] {
        switch self {
        case .array(let a): return a.compactMap(\.stringValue)
        case .null: return []
        default: return stringValue.map { [$0] } ?? []
        }
    }

    /// Compact, key-sorted JSON text.
    public var compactJSON: String {
        if case .string(let s) = self { return s }
        guard let data = try? JSONSerialization.data(
            withJSONObject: anyValue,
            options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]
        ) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    public var prettyJSON: String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: anyValue,
            options: [.fragmentsAllowed, .sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        ) else { return compactJSON }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Flexible key lookup

    /// Normalizes a key so `rule_id`, `ruleId`, `RULE-ID` all compare equal.
    public static func normalize(_ key: String) -> String {
        key.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Looks up the first matching key on this object only (no recursion).
    public func value(_ keys: [String]) -> JSONValue? {
        guard let obj = objectValue else { return nil }
        let index = Dictionary(obj.map { (Self.normalize($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        for k in keys {
            if let v = index[Self.normalize(k)], v != .null { return v }
        }
        return nil
    }

    /// Breadth-first lookup through nested objects, up to `depth` levels.
    public func deepValue(_ key: String, depth: Int = 3) -> JSONValue? {
        var level: [JSONValue] = [self]
        for _ in 0...depth {
            var next: [JSONValue] = []
            for node in level {
                if let v = node.value([key]) { return v }
                if let obj = node.objectValue {
                    next.append(contentsOf: obj.values.filter { $0.objectValue != nil })
                }
            }
            if next.isEmpty { break }
            level = next
        }
        return nil
    }

    /// First non-empty string among candidate keys (tried in order, each searched in nested objects).
    public func string(_ keys: [String], deep: Bool = true) -> String? {
        for k in keys {
            let v = deep ? deepValue(k) : value([k])
            if let s = v?.stringValue?.trimmingCharacters(in: .whitespaces), !s.isEmpty { return s }
        }
        return nil
    }

    public func string(_ keys: String...) -> String? { string(keys) }
}
