import XCTest
@testable import SbxKit

final class ParserTests: XCTestCase {
    private func json(_ s: String) -> JSONValue {
        guard let v = JSONValue.parse(s) else { XCTFail("bad JSON: \(s)"); return .null }
        return v
    }

    // MARK: Rules

    func testFlatRuleArray() {
        let rules = Parsers.rules(from: json("""
        [{"rule_id":"r1","decision":"allow","resource":"api.anthropic.com","sandbox":"","source":"local"},
         {"ruleId":"r2","action":"deny","host":"ads.example.com","sandbox":"my-sbx","protocols":["tcp","udp"]}]
        """))
        XCTAssertEqual(rules.count, 2)
        XCTAssertEqual(rules[0].ruleID, "r1")
        XCTAssertTrue(rules[0].isAllow)
        XCTAssertNil(rules[0].sandbox, "empty sandbox means global")
        XCTAssertEqual(rules[1].resource, "ads.example.com")
        XCTAssertTrue(rules[1].isDeny)
        XCTAssertEqual(rules[1].sandbox, "my-sbx")
        XCTAssertEqual(rules[1].protocols, "tcp, udp")
        XCTAssertEqual(rules[1].removeArgs(), ["policy", "rm", "network", "--id", "r2", "--sandbox", "my-sbx", "--force"])
    }

    func testPoliciesWithNestedRulesInheritFields() {
        let rules = Parsers.rules(from: json("""
        {"policies":[
          {"id":"pol-1","name":"balanced","source":"local","decision":"allow",
           "rules":[{"id":"a","resources":["*.npmjs.org","registry.yarnpkg.com"]},
                    {"id":"b","resource":"api.github.com","method":["GET","HEAD"],"path":"/repos/**"}]},
          {"id":"pol-2","name":"org","source":"org","decision":"deny","sandbox":"s1",
           "rules":[{"id":"c","resource":"evil.test"}]}
        ]}
        """))
        XCTAssertEqual(rules.count, 4, "multi-host rule expands to one row per host")
        XCTAssertEqual(rules[0].ruleID, "a", "rule id must not be shadowed by policy id")
        XCTAssertEqual(rules[0].resource, "*.npmjs.org")
        XCTAssertEqual(rules[1].resource, "registry.yarnpkg.com")
        XCTAssertEqual(rules[1].ruleSize, 2)
        XCTAssertEqual(rules[0].policyName, "balanced")
        XCTAssertTrue(rules[0].isAllow)
        XCTAssertEqual(rules[2].methods, "GET, HEAD")
        XCTAssertEqual(rules[2].path, "/repos/**")
        XCTAssertTrue(rules[2].isHTTP)
        XCTAssertEqual(rules[3].sandbox, "s1")
        XCTAssertNotNil(rules[3].removalBlockedReason, "org rules aren't removable")
    }

    func testRemoveByResourceWhenNoID() {
        var rule = Parsers.rules(from: json(#"[{"decision":"allow","host":"api.example.com","method":"GET","path":"/v1/**","query":["a=b"]}]"#))[0]
        XCTAssertNil(rule.ruleID)
        XCTAssertEqual(rule.removeArgs(), ["policy", "rm", "network", "--resource", "api.example.com",
                                           "--method", "GET", "--path", "/v1/**", "--query", "a=b", "--force"])
        rule.sandbox = "x"
        XCTAssertEqual(rule.removeArgs().suffix(3), ["--sandbox", "x", "--force"])
    }

    func testJSONWithLeadingWarning() {
        let v = JSONValue.parse("WARNING: something\n[{\"decision\":\"allow\",\"resource\":\"a.com\"}]")
        XCTAssertEqual(v.map(Parsers.rules(from:))?.count, 1)
    }

    // MARK: Drafts

    func testDraftArgs() {
        var d = RuleDraft(decision: .allow, hosts: "a.com, *.b.com\nc.com")
        XCTAssertEqual(d.args(), ["policy", "allow", "network", "a.com,*.b.com,c.com"])

        d.sandbox = "dev"
        d.udp = true
        d.methods = ["POST", "GET"]
        d.path = "/v1/**"
        d.queries = "x=1\n\ny=2"
        XCTAssertNil(d.validationError)
        XCTAssertEqual(d.args(), ["policy", "allow", "network", "--sandbox", "dev", "--protocol", "tcp,udp",
                                  "--method", "GET,POST", "--path", "/v1/**", "--query", "x=1", "--query", "y=2",
                                  "a.com,*.b.com,c.com"])

        let deny = RuleDraft(decision: .deny, hosts: "x.com")
        XCTAssertEqual(deny.args(), ["policy", "deny", "network", "x.com"], "deny defaults to tcp+udp, so no flag")
    }

    func testDraftValidation() {
        var d = RuleDraft(hosts: "a.com")
        d.path = "/x"
        XCTAssertNotNil(d.validationError, "path needs a method")
        d.methods = ["ANY"]
        XCTAssertNil(d.validationError)
        XCTAssertTrue(d.args().contains("ANY"))
        d.path = "x"
        XCTAssertNotNil(d.validationError)
    }

    // MARK: Settings

    func testSettingsArray() {
        let s = Parsers.settings(from: json("""
        [{"key":"browser.enabled","value":true,"type":"bool","source":"default","default":true,"description":"Open URLs"},
         {"key":"kit.allowedSources","value":["docker.io/"],"type":"json","source":"override"},
         {"key":"model.server.enabled","value":false,"type":"bool","restart":true},
         {"key":"daemon.log.maxSizeMB","value":50,"type":"int"},
         {"key":"secret.allowPlaintextHTTP","value":"none","type":"string"}]
        """))
        XCTAssertEqual(s.count, 5)
        let byKey = Dictionary(uniqueKeysWithValues: s.map { ($0.key, $0) })
        XCTAssertEqual(byKey["browser.enabled"]?.kind, .bool)
        XCTAssertEqual(byKey["browser.enabled"]?.group, "browser")
        XCTAssertEqual(byKey["kit.allowedSources"]?.kind, .json)
        XCTAssertEqual(byKey["kit.allowedSources"]?.editableText, #"["docker.io/"]"#)
        XCTAssertTrue(byKey["kit.allowedSources"]!.isOverridden)
        XCTAssertTrue(byKey["model.server.enabled"]!.restartRequired)
        XCTAssertEqual(byKey["daemon.log.maxSizeMB"]?.editableText, "50")
        XCTAssertEqual(byKey["secret.allowPlaintextHTTP"]?.choices, ["none", "localhost", "all"])
    }

    func testSettingsKeyedObject() {
        let s = Parsers.settings(from: json("""
        {"telemetry.disabled":{"value":"false","type":"boolean","source":"envvar"},
         "proxy":{"value":"","type":"string","source":"default"}}
        """))
        XCTAssertEqual(s.map(\.key), ["proxy", "telemetry.disabled"])
        XCTAssertEqual(s[1].kind, .bool)
        XCTAssertTrue(s[1].isFromEnvironment)
    }

    // MARK: Log

    func testLogBuckets() {
        let entries = Parsers.logEntries(from: json("""
        {"allowed":[{"host":"api.anthropic.com:443","rule":"balanced","proxy":"https","count":12}],
         "blocked":[{"host":"tracker.example.com","count":3,"sandbox":"s1"}]}
        """))
        XCTAssertEqual(entries.count, 2)
        let blocked = entries.first { $0.isBlocked }
        XCTAssertEqual(blocked?.host, "tracker.example.com")
        XCTAssertEqual(blocked?.sandbox, "s1")
        let allowed = entries.first { !$0.isBlocked }
        XCTAssertEqual(allowed?.hostForRule, "api.anthropic.com")
        XCTAssertEqual(allowed?.count, "12")
    }

    // MARK: Approvals

    func testApprovals() {
        let a = Parsers.approvals(from: json("""
        {"approvals":[{"id":"ap1","sandbox":"s1","summary":"Reach pypi.org",
          "options":[{"id":"allow-once","label":"Allow once"},{"id":"deny","label":"Deny","description":"Block it"}]}]}
        """))
        XCTAssertEqual(a.count, 1)
        XCTAssertEqual(a[0].id, "ap1")
        XCTAssertEqual(a[0].options.map(\.id), ["allow-once", "deny"])
        XCTAssertEqual(a[0].options[1].detail, "Block it")
    }

    func testShellQuote() {
        XCTAssertEqual(ShellQuote.quote("api.example.com"), "api.example.com")
        XCTAssertEqual(ShellQuote.quote("**"), "'**'")
        XCTAssertEqual(ShellQuote.quote("it's"), #"'it'\''s'"#)
    }
}

final class RealOutputTests: XCTestCase {
    /// Shape captured from `sbx settings ls --json` (v0.56.0) while signed out.
    func testSbx056Settings() {
        let s = Parsers.settings(from: JSONValue.parse("""
        [{"default":0,"description":"Days to keep rotated daemon logs","key":"daemon.log.maxAgeDays","requires_restart":true,"source":"default","type":"int","value":0},
         {"default":false,"description":"Allow pasting host clipboard images","error":"administrator settings are unavailable; if you are not signed in, run 'sbx login', then retry","key":"clipboard.imagePaste","source":"unavailable","type":"bool"},
         {"default":[],"description":"Trusted signers","key":"kit.trustedSigners","source":"default","type":"json","value":[{"issuer":"https://x"}]},
         {"default":"","description":"Proxy","env_var":"DOCKER_SANDBOXES_PROXY","key":"proxy.sandbox","source":"default","type":"string","value":""}]
        """)!)
        let byKey = Dictionary(uniqueKeysWithValues: s.map { ($0.key, $0) })
        XCTAssertEqual(byKey["daemon.log.maxAgeDays"]?.restartRequired, true)
        XCTAssertEqual(byKey["daemon.log.maxAgeDays"]?.kind, .int)
        XCTAssertEqual(byKey["clipboard.imagePaste"]?.isUnavailable, true)
        XCTAssertNotNil(byKey["clipboard.imagePaste"]?.error)
        XCTAssertEqual(byKey["kit.trustedSigners"]?.kind, .json)
        XCTAssertEqual(byKey["kit.trustedSigners"]?.isUnavailable, false)
        XCTAssertEqual(byKey["proxy.sandbox"]?.envVar, "DOCKER_SANDBOXES_PROXY")
    }
}

extension RealOutputTests {
    /// Shape captured from `sbx policy ls --json` (v0.56.0) after `sbx policy init balanced`,
    /// plus a user-added single-host rule.
    func testSbx056PolicyList() {
        let rules = Parsers.rules(from: JSONValue.parse("""
        {"rules":[
          {"id":"default-ai-services","name":"default-ai-services","policy_id":"local-policy","scope":"global",
           "applies_to":"all","resource_type":"network","decision":"allow",
           "resources":["api.anthropic.com:443","**.openai.com:443"],"origin":"local","layer":"local",
           "status":"active","editable":true,"provenance":{"created_via":"default"},"actions":["net:connect:tcp"]},
          {"id":"5be65cd7-fa97","name":"","policy_id":"local-policy","scope":"global","applies_to":"all",
           "resource_type":"network","decision":"deny","resources":["ads.example.com"],"origin":"local",
           "status":"active","editable":false,"provenance":{"created_via":"added"},"actions":["net:connect:tcp","net:connect:udp"]}
        ]}
        """)!)
        XCTAssertEqual(rules.map(\.resource), ["api.anthropic.com:443", "**.openai.com:443", "ads.example.com"])
        let first = rules[0]
        XCTAssertEqual(first.ruleID, "default-ai-services")
        XCTAssertNil(first.sandbox, "scope global / applies_to all = every sandbox")
        XCTAssertEqual(first.type, "network")
        XCTAssertEqual(first.source, "local")
        XCTAssertEqual(first.createdVia, "default")
        XCTAssertEqual(first.protocols, "tcp")
        XCTAssertEqual(first.policyName, "default-ai-services")
        XCTAssertTrue(first.isPartOfGroup)
        XCTAssertEqual(first.removeArgs(), ["policy", "rm", "network", "--id", "default-ai-services", "--force"])

        let deny = rules[2]
        XCTAssertTrue(deny.isDeny)
        XCTAssertFalse(deny.isPartOfGroup)
        XCTAssertEqual(deny.protocols, "tcp,udp")
        XCTAssertEqual(deny.policyName, "local-policy", "empty rule name falls back to policy id")
        XCTAssertNotNil(deny.removalBlockedReason, "editable:false blocks removal")
    }
}
