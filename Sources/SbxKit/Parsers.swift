import Foundation

/// Turns `sbx … --json` output into models.
///
/// The JSON shapes aren't documented, so each parser accepts several plausible
/// layouts (top-level arrays, wrapper objects, policies containing nested rules,
/// key→record maps) and looks fields up by a list of candidate names.
public enum Parsers {
    static let containerKeys: Set<String> = [
        "rules", "policies", "items", "data", "entries", "results", "list",
        "settings", "approvals", "pending", "sandboxes", "logs", "requests",
    ].reduce(into: []) { $0.insert(JSONValue.normalize($1)) }

    static let globalScopeNames: Set<String> = ["", "*", "all", "global", "(all)", "allsandboxes", "-", "none"]

    // MARK: Generic flattening

    /// Collects "leaf" record objects, merging scalar fields from enclosing objects
    /// (so a rule nested inside a policy inherits the policy's sandbox, source, etc.).
    /// Parent `id`/`name` are renamed to `policy_id`/`policy_name` so they don't
    /// shadow the leaf's own identity.
    static func records(in json: JSONValue, groupKeyName: String = "group") -> [JSONValue] {
        var out: [JSONValue] = []

        func visit(_ v: JSONValue, inherited: [String: JSONValue]) {
            switch v {
            case .array(let items):
                for item in items { visit(item, inherited: inherited) }
            case .object(let obj):
                let nested = obj.filter { $0.value.isArrayOfObjects || (containerKeys.contains(JSONValue.normalize($0.key)) && $0.value.arrayValue != nil) }
                if nested.isEmpty {
                    out.append(.object(inherited.merging(obj) { _, new in new }))
                    return
                }
                var inh = inherited
                for (k, val) in obj where val.isScalar || (val.objectValue == nil && val.stringValue != nil) {
                    switch JSONValue.normalize(k) {
                    case "id": inh["policy_id"] = val
                    case "name": inh["policy_name"] = val
                    default: inh[k] = val
                    }
                }
                for (k, val) in nested.sorted(by: { $0.key < $1.key }) {
                    var childInh = inh
                    if !containerKeys.contains(JSONValue.normalize(k)) {
                        childInh[groupKeyName] = .string(k)
                    }
                    visit(val, inherited: childInh)
                }
            default:
                break
            }
        }

        visit(json, inherited: [:])
        return out
    }

    static func normalizeScope(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespaces) else { return nil }
        return globalScopeNames.contains(JSONValue.normalize(s)) || globalScopeNames.contains(s.lowercased()) ? nil : s
    }

    // MARK: Policy rules

    public static func rules(from json: JSONValue) -> [PolicyRule] {
        let recs = records(in: json)
        var result: [PolicyRule] = []
        for rec in recs {
            let ruleID = rec.string(["rule_id", "ruleId", "id", "uid"], deep: false)
                ?? rec.string(["rule_id", "ruleId"])
            var resource = rec.string([
                "resource", "resources", "host", "hosts", "pattern", "patterns",
                "domain", "domains", "destination", "destinations", "match", "target",
                "rule", "value", "address", "cidr",
            ]) ?? ""
            if resource.isEmpty, let p = rec.string(["path", "paths"]), rec.string(["type"])?.lowercased().contains("file") == true {
                resource = p
            }
            if resource.isEmpty && ruleID == nil { continue }

            let explicitDecision = rec.string(["decision", "action", "effect", "verdict", "mode", "access"])
            let decision: String
            if let d = explicitDecision {
                decision = d
            } else if let allowed = rec.value(["allow", "allowed"])?.boolValue {
                decision = allowed ? "allow" : "deny"
            } else {
                decision = "?"
            }

            let type = rec.string(["resource_type", "resourceType", "type", "kind", "rule_type", "ruleType"])
            let methods = rec.string(["method", "methods", "http_method", "httpMethods"])
            var path = rec.string(["http_path", "httpPath", "path", "paths"])
            if type?.lowercased().contains("file") == true { path = nil }
            let queries = (rec.deepValue("query") ?? rec.deepValue("queries"))?.stringList ?? []

            // sbx 0.56: {"scope": "global", "applies_to": "all"}; a sandbox-scoped rule presumably
            // names the sandbox in applies_to/sandbox. "scope" values like "sandbox" are kinds, not names.
            let scopeKinds: Set<String> = ["sandbox", "local", "org", "kit", "global", "all"]
            let scopeField = rec.string(["scope"]).flatMap { scopeKinds.contains($0.lowercased()) ? nil : $0 }
            let sandbox = normalizeScope(rec.string(["sandbox", "sandbox_name", "sandboxName", "applies_to", "appliesTo"]) ?? scopeField)

            // Protocol: explicit field, or derived from actions like "net:connect:tcp".
            var protocols = rec.string(["protocol", "protocols", "proto"])
            if protocols == nil, let actions = rec.value(["actions"])?.stringList, !actions.isEmpty {
                let protos = actions.compactMap { a -> String? in
                    let last = a.split(separator: ":").last.map { String($0).lowercased() } ?? ""
                    return ["tcp", "udp"].contains(last) ? last : nil
                }
                if !protos.isEmpty { protocols = Array(Set(protos)).sorted().joined(separator: ",") }
            }

            // One row per host; a multi-host rule becomes several rows sharing its rule ID.
            let resourceList = (rec.value(["resources", "hosts", "patterns", "domains", "destinations"])?.stringList ?? [])
                .filter { !$0.isEmpty }
            let hosts = resourceList.count > 1 ? resourceList : [resource]
            let ruleLabel = rec.string(["rule_name", "ruleName", "name"], deep: false)
                ?? rec.string(["policy_name", "policyName", "policy", "policy_id", "group"])
            for host in hosts {
                result.append(PolicyRule(
                id: "\(result.count):\(ruleID ?? "")|\(host)",
                ruleID: ruleID,
                decision: decision,
                resource: host,
                type: type,
                sandbox: sandbox,
                source: rec.string(["source", "origin"]),
                createdVia: rec.string(["created_via", "createdVia", "via"]),
                protocols: protocols,
                methods: methods.flatMap { $0.isEmpty || $0 == "*" ? nil : $0 },
                path: path.flatMap { $0 == "/**" ? nil : $0 },
                queries: queries,
                status: rec.string(["status", "state", "active"]),
                policyName: ruleLabel,
                ruleSize: hosts.count,
                editable: rec.value(["editable"])?.boolValue ?? true,
                raw: rec
                ))
            }
        }
        return result
    }

    // MARK: Settings

    public static func settings(from json: JSONValue) -> [SettingItem] {
        var recs: [(String?, JSONValue)] = []

        // Shape A: {"key": {record}, ...}   Shape B: [ {key: …}, … ] or {"settings": [ … ]}
        if let obj = json.objectValue,
           !obj.isEmpty,
           obj.values.allSatisfy({ $0.objectValue != nil }),
           obj.values.allSatisfy({ $0.value(["key", "name", "setting"]) == nil }) {
            recs = obj.map { ($0.key, $0.value) }
        } else if let obj = json.objectValue,
                  obj.count > 0,
                  obj.values.allSatisfy(\.isScalar),
                  json.value(["key", "name"]) == nil {
            // Shape C: flat {"key": value}
            recs = obj.map { ($0.key, .object(["value": $0.value])) }
        } else {
            recs = records(in: json).map { (nil, $0) }
        }

        return recs.compactMap { (k, rec) -> SettingItem? in
            guard let key = k ?? rec.string(["key", "name", "setting", "id"], deep: false) else { return nil }
            let restart = rec.value(["restart", "requires_restart", "restart_required", "restartRequired", "needs_restart"])
            let restartRequired: Bool = {
                guard let r = restart else { return false }
                if let b = r.boolValue { return b }
                return !(r.stringValue ?? "").isEmpty   // e.g. "daemon"
            }()
            return SettingItem(
                key: key,
                value: rec.value(["value", "effective", "effective_value", "evaluated", "current"]) ?? .null,
                typeName: rec.string(["type", "kind", "value_type"], deep: false),
                source: rec.string(["source", "origin"], deep: false),
                defaultValue: rec.value(["default", "default_value", "defaultValue"]),
                description: rec.string(["description", "desc", "help", "usage", "summary"], deep: false),
                restartRequired: restartRequired,
                allowedValues: rec.value(["allowed", "allowed_values", "allowedValues", "enum", "choices", "values"])?.stringList ?? [],
                error: rec.string(["error", "err"], deep: false),
                envVar: rec.string(["env_var", "envVar", "env"], deep: false)
            )
        }
        .sorted { $0.key < $1.key }
    }

    // MARK: Activity log

    public static func logEntries(from json: JSONValue) -> [LogEntry] {
        // {"allowed": [...], "blocked": [...]} — decision comes from the bucket name.
        let recs = records(in: json, groupKeyName: "_bucket")
        return recs.enumerated().compactMap { i, rec in
            guard let host = rec.string(["host", "hostname", "destination", "domain", "sni", "target", "resource", "address", "url"]) else { return nil }
            var decision = rec.string(["decision", "action", "verdict", "result", "outcome", "status"])
            if decision == nil, let bucket = rec.string(["_bucket"], deep: false) {
                decision = bucket
            }
            if decision == nil, let allowed = rec.value(["allowed", "allow"])?.boolValue {
                decision = allowed ? "allowed" : "blocked"
            }
            return LogEntry(
                id: "\(i):\(host)",
                host: host,
                decision: decision ?? "?",
                rule: rec.string(["rule", "matched_rule", "matchedRule", "matched", "policy", "reason", "rule_id"]),
                proxy: rec.string(["proxy", "proxy_type", "proxyType", "via", "transport", "protocol"]),
                count: rec.string(["count", "requests", "request_count", "requestCount", "hits", "total"]),
                sandbox: rec.string(["sandbox", "sandbox_name", "sandboxName"]),
                lastSeen: rec.string(["last_seen", "lastSeen", "last", "timestamp", "time", "updated_at", "at"]),
                raw: rec
            )
        }
    }

    // MARK: Approvals

    public static func approvals(from json: JSONValue) -> [Approval] {
        // Options arrays are records themselves; stop flattening at the approval level.
        let list: [JSONValue]
        if let a = json.arrayValue {
            list = a
        } else if let inner = json.value(["approvals", "pending", "items", "data", "results"])?.arrayValue {
            list = inner
        } else if json.objectValue != nil, json.value(["id", "approval_id"]) != nil {
            list = [json]
        } else {
            list = []
        }
        return list.compactMap(approval(from:))
    }

    public static func approval(from rec: JSONValue) -> Approval? {
        guard rec.objectValue != nil,
              let id = rec.string(["approval_id", "approvalId", "id"], deep: false) ?? rec.string(["approval_id", "id"])
        else { return nil }

        let optionsJSON = rec.value(["options", "choices", "responses", "actions"])?.arrayValue ?? []
        let options: [ApprovalOption] = optionsJSON.enumerated().compactMap { i, o in
            if let s = o.stringValue { return ApprovalOption(id: s, label: s, detail: nil) }
            guard let oid = o.string(["id", "option_id", "optionId", "key", "value", "name"], deep: false) else { return nil }
            let label = o.string(["label", "title", "name", "summary"], deep: false) ?? oid
            let detail = o.string(["description", "detail", "details", "help"], deep: false)
            return ApprovalOption(id: oid, label: label, detail: detail == label ? nil : detail)
        }

        let summary = rec.string(["summary", "description", "message", "title", "prompt", "request", "resource", "host", "destination"])
            ?? (rec.deepValue("request")?.compactJSON ?? id)

        return Approval(
            id: id,
            sandbox: rec.string(["sandbox", "sandbox_name", "sandboxName"]),
            summary: summary,
            kind: rec.string(["type", "kind", "category"]),
            created: rec.string(["created_at", "createdAt", "requested_at", "time", "timestamp"]),
            options: options,
            raw: rec
        )
    }

    // MARK: Sandboxes

    public static func sandboxes(from json: JSONValue) -> [SandboxInfo] {
        records(in: json).compactMap { rec in
            guard let name = rec.string(["name", "sandbox", "id"], deep: false) else { return nil }
            return SandboxInfo(
                name: name,
                status: rec.string(["status", "state"]),
                agent: rec.string(["agent", "template", "image"])
            )
        }
    }

    /// Fallback for `sbx ls` table output: first column of each non-header row.
    public static func sandboxNames(fromTable text: String) -> [SandboxInfo] {
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count > 1 else { return [] }
        return lines.dropFirst().compactMap { line in
            let first = line.split(separator: " ", omittingEmptySubsequences: true).first.map(String.init)
            guard let name = first, !name.isEmpty else { return nil }
            return SandboxInfo(name: name, status: nil, agent: nil)
        }
    }
}
