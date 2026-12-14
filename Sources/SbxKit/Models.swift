import Foundation

// MARK: - Policy rules

public struct PolicyRule: Identifiable, Hashable, Sendable {
    public var id: String
    public var ruleID: String?
    public var decision: String          // "allow" / "deny" / other
    public var resource: String
    public var type: String?             // network / http / filesystem
    public var sandbox: String?          // nil = applies to all sandboxes
    public var source: String?           // local / org / kit
    public var createdVia: String?       // default / added / provisioned / approval
    public var protocols: String?
    public var methods: String?
    public var path: String?
    public var queries: [String]
    public var status: String?
    public var policyName: String?
    /// Number of hosts in the underlying rule. sbx groups many hosts into one rule
    /// (e.g. `default-package-managers`); the app shows one row per host.
    public var ruleSize: Int = 1
    public var editable: Bool = true
    public var raw: JSONValue

    public var isAllow: Bool { decision.lowercased().hasPrefix("allow") }
    public var isDeny: Bool {
        let d = decision.lowercased()
        return d.hasPrefix("deny") || d.hasPrefix("block") || d.hasPrefix("reject")
    }

    public var isHTTP: Bool { methods != nil || path != nil || !queries.isEmpty }

    /// Org rules are admin-managed and kit rules belong to a kit; only local rules can be removed here.
    public var removalBlockedReason: String? {
        let s = source?.lowercased() ?? ""
        if !editable { return "Marked read-only by sbx" }
        if s.contains("org") { return "Managed by your organization" }
        if s.contains("kit") { return "Provided by a kit" }
        if type?.lowercased().contains("file") == true { return "Filesystem rules can't be removed from the CLI" }
        return nil
    }

    public var scopeLabel: String { sandbox ?? "All sandboxes" }

    public var httpSummary: String {
        var parts: [String] = []
        if let m = methods { parts.append(m) }
        if let p = path { parts.append(p) }
        if !queries.isEmpty { parts.append("?" + queries.joined(separator: "&")) }
        return parts.joined(separator: " ")
    }

    /// True when this row is one host inside a multi-host rule (e.g. the built-in
    /// `default-package-managers`). Removing it removes the whole rule.
    public var isPartOfGroup: Bool { ruleSize > 1 }

    /// `sbx policy rm network …` arguments: by rule ID when known, otherwise by resource.
    /// Never combines --id and --resource (sbx 0.56 removes the rule but reports "not found").
    /// --force skips sbx's own prompt; the app confirms before calling this.
    public func removeArgs() -> [String] {
        var args = ["policy", "rm", "network"]
        if let rid = ruleID {
            args += ["--id", rid]
        } else {
            args += ["--resource", resource]
            if let m = methods { args += ["--method", m.replacingOccurrences(of: " ", with: "")] }
            if let p = path { args += ["--path", p] }
            for q in queries { args += ["--query", q] }
        }
        if let s = sandbox { args += ["--sandbox", s] }
        args.append("--force")
        return args
    }
}

/// Input for `sbx policy allow|deny network`.
public struct RuleDraft: Equatable, Sendable {
    public enum Decision: String, CaseIterable, Sendable { case allow, deny }

    public static let httpMethods = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "ANY"]

    public var decision: Decision = .allow
    public var hosts: String = ""
    public var sandbox: String = ""
    public var tcp: Bool = true
    public var udp: Bool = false
    public var methods: Set<String> = []
    public var path: String = ""
    public var queries: String = ""   // one name=value per line

    public init(decision: Decision = .allow, hosts: String = "", sandbox: String = "") {
        self.decision = decision
        self.hosts = hosts
        self.sandbox = sandbox
        applyProtocolDefaults()
    }

    /// Allow rules default to TCP; deny rules default to TCP+UDP.
    public mutating func applyProtocolDefaults() {
        tcp = true
        udp = decision == .deny
    }

    public var hostList: [String] {
        hosts.split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    public var queryList: [String] {
        queries.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    public var validationError: String? {
        if hostList.isEmpty { return "Enter at least one host." }
        if !tcp && !udp { return "Pick at least one protocol." }
        let trimmedPath = path.trimmingCharacters(in: .whitespaces)
        if (!trimmedPath.isEmpty || !queryList.isEmpty) && methods.isEmpty {
            return "A path or query restriction needs at least one HTTP method (use ANY for all)."
        }
        if !trimmedPath.isEmpty && !trimmedPath.hasPrefix("/") { return "Paths must start with /." }
        if let bad = queryList.first(where: { !$0.contains("=") }) { return "Query \"\(bad)\" must look like name=value." }
        return nil
    }

    public func args() -> [String] {
        var args = ["policy", decision.rawValue, "network"]
        let sb = sandbox.trimmingCharacters(in: .whitespaces)
        if !sb.isEmpty { args += ["--sandbox", sb] }

        let isDefaultProtocol = decision == .allow ? (tcp && !udp) : (tcp && udp)
        if !isDefaultProtocol {
            args += ["--protocol", [tcp ? "tcp" : nil, udp ? "udp" : nil].compactMap { $0 }.joined(separator: ",")]
        }
        if !methods.isEmpty {
            let ordered = Self.httpMethods.filter(methods.contains)
            args += ["--method", ordered.contains("ANY") ? "ANY" : ordered.joined(separator: ",")]
        }
        let p = path.trimmingCharacters(in: .whitespaces)
        if !p.isEmpty { args += ["--path", p] }
        for q in queryList { args += ["--query", q] }
        args.append(hostList.joined(separator: ","))
        return args
    }
}

// MARK: - Settings

public struct SettingItem: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case bool, int, float, string, json }

    public var id: String { key }
    public var key: String
    public var value: JSONValue
    public var typeName: String?
    public var source: String?
    public var defaultValue: JSONValue?
    public var description: String?
    public var restartRequired: Bool
    public var allowedValues: [String]
    public var error: String? = nil
    public var envVar: String? = nil

    /// sbx reports `source: "unavailable"` (with an `error`) when it can't evaluate a setting,
    /// e.g. admin-controlled settings while signed out.
    public var isUnavailable: Bool { source?.lowercased() == "unavailable" || (value == .null && error != nil) }

    public var group: String {
        String(key.split(separator: ".").first ?? Substring(key))
    }

    public var kind: Kind {
        let t = (typeName ?? "").lowercased()
        if t.contains("bool") { return .bool }
        if t.contains("int") { return .int }
        if t.contains("float") || t.contains("double") || t.contains("number") { return .float }
        if t.contains("json") || t.contains("array") || t.contains("object") || t.contains("list") || t.contains("map") || t.contains("[]") { return .json }
        if t.contains("str") { return .string }
        switch value {
        case .bool: return .bool
        case .number(let n): return n == n.rounded() ? .int : .float
        case .array, .object: return .json
        default: return .string
        }
    }

    public var boolValue: Bool { value.boolValue ?? false }

    /// Text representation suitable for `sbx settings set`.
    public var editableText: String {
        switch kind {
        case .json: return value == .null ? "" : value.compactJSON
        default: return value.stringValue ?? ""
        }
    }

    public var defaultText: String? {
        guard let d = defaultValue else { return nil }
        return kind == .json ? d.compactJSON : d.stringValue
    }

    public var isOverridden: Bool { source?.lowercased().contains("override") == true || source?.lowercased() == "user" }
    public var isFromEnvironment: Bool { source?.lowercased().contains("env") == true }

    /// Enum choices for string settings, from the CLI if it reports them, otherwise from the docs.
    public var choices: [String] {
        if !allowedValues.isEmpty { return allowedValues }
        return Self.knownChoices[key] ?? []
    }

    static let knownChoices: [String: [String]] = [
        "secret.allowPlaintextHTTP": ["none", "localhost", "all"],
        "diagnostics.autoUpload": ["", "yes", "no"],
        "skills.defaultMode": ["readonly", "readwrite", "off"],
    ]
}

// MARK: - Activity log

public struct LogEntry: Identifiable, Hashable, Sendable {
    public var id: String
    public var host: String
    public var decision: String
    public var rule: String?
    public var proxy: String?
    public var count: String?
    public var sandbox: String?
    public var lastSeen: String?
    public var raw: JSONValue

    public var isBlocked: Bool {
        let d = decision.lowercased()
        return d.contains("block") || d.contains("deny") || d.contains("reject")
    }

    /// Host without a trailing `:port`, for turning into a rule.
    public var hostForRule: String {
        if host.hasPrefix("[") { return host }  // IPv6 literal, leave alone
        let parts = host.split(separator: ":")
        if parts.count == 2, Int(parts[1]) != nil { return String(parts[0]) }
        return host
    }
}

// MARK: - Approvals

public struct ApprovalOption: Identifiable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var detail: String?
}

public struct Approval: Identifiable, Hashable, Sendable {
    public var id: String
    public var sandbox: String?
    public var summary: String
    public var kind: String?
    public var created: String?
    public var options: [ApprovalOption]
    public var raw: JSONValue
}

// MARK: - Sandboxes

public struct SandboxInfo: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var status: String?
    public var agent: String?
}
