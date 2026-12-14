import AppKit
import Foundation
import Observation
import SbxKit

struct CommandRecord: Identifiable {
    let id = UUID()
    let date: Date
    let result: CommandResult
}

struct Banner: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

enum PolicyPreset: String, CaseIterable, Identifiable {
    case allowAll = "allow-all", balanced, denyAll = "deny-all"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .allowAll: "Open (allow-all)"
        case .balanced: "Balanced"
        case .denyAll: "Locked down (deny-all)"
        }
    }
    var detail: String {
        switch self {
        case .allowAll: "Allow all outbound traffic."
        case .balanced: "Allow typical development traffic: AI services, package registries, etc."
        case .denyAll: "Block all outbound traffic unless explicitly allowed."
        }
    }
}

@MainActor
@Observable
final class AppModel {
    // CLI location
    var sbxPath: String?
    var locating = true
    var customPath: String = UserDefaults.standard.string(forKey: "sbxPath") ?? "" {
        didSet { UserDefaults.standard.set(customPath, forKey: "sbxPath") }
    }
    var version: String?

    // Policy
    var rules: [PolicyRule] = []
    var rulesError: String?
    var rulesRaw: String = ""
    var showInactiveRules = false
    var loadingRules = false

    // Settings
    var settings: [SettingItem] = []
    var settingsError: String?
    var loadingSettings = false
    var daemonRestartSuggested = false

    // Approvals
    var approvals: [Approval] = []
    var approvalsError: String?
    var approvalsRaw: String = ""

    // Activity
    var logEntries: [LogEntry] = []
    var logError: String?
    var logRaw: String = ""
    var loadingLog = false

    // Sandboxes (for scope pickers)
    var sandboxes: [SandboxInfo] = []

    // Command log + feedback
    var commandLog: [CommandRecord] = []
    var banner: Banner?
    var busy = false
    var needsLogin = false

    // MARK: Setup

    func locate() async {
        locating = true
        sbxPath = await SbxLocator.locate(customPath: customPath)
        locating = false
        if sbxPath != nil {
            await loadVersion()
            await refreshAll()
        }
    }

    func loadVersion() async {
        guard let r = await run(["version"], record: false, quiet: true), r.ok else { return }
        version = r.stdout
            .split(separator: "\n")
            .first(where: { $0.lowercased().contains("version") })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            ?? r.stdout.split(separator: "\n").first.map(String.init)
    }

    func refreshAll() async {
        async let a: Void = loadRules()
        async let b: Void = loadSettings()
        async let c: Void = loadApprovals()
        async let d: Void = loadSandboxes()
        _ = await (a, b, c, d)
    }

    // MARK: Running commands

    /// Runs `sbx <args>` non-interactively. Failures surface as a banner unless `quiet`.
    @discardableResult
    func run(_ args: [String], record: Bool = true, quiet: Bool = false, timeout: TimeInterval = 60) async -> CommandResult? {
        guard let path = sbxPath else {
            if !quiet { show("sbx CLI not found", error: true) }
            return nil
        }
        // --no-input makes commands fail with a hint instead of waiting on a prompt we can't answer.
        var full = args
        if let sep = full.firstIndex(of: "--") {
            full.insert("--no-input", at: sep)
        } else {
            full.append("--no-input")
        }
        let result = await ProcessRunner.run(executable: path, args: full, timeout: timeout)
        if record || !result.ok {
            commandLog.insert(CommandRecord(date: Date(), result: result), at: 0)
            if commandLog.count > 300 { commandLog.removeLast(commandLog.count - 300) }
        }
        if result.errorMessage.lowercased().contains("not signed in") {
            needsLogin = true
        } else if result.ok, ["policy", "ls"].contains(args.first ?? "") {
            needsLogin = false
        }
        if !result.ok && !quiet { show(result.errorMessage, error: true) }
        return result
    }

    /// Runs a mutating command with a busy indicator, then shows its output as a banner.
    @discardableResult
    func mutate(_ args: [String], success: String? = nil, timeout: TimeInterval = 60) async -> Bool {
        busy = true
        defer { busy = false }
        guard let r = await run(args, timeout: timeout) else { return false }
        if r.ok {
            let out = r.combinedOutput
            show(success ?? (out.isEmpty ? "Done" : out), error: false)
            if out.lowercased().contains("daemon restart") { daemonRestartSuggested = true }
        }
        return r.ok
    }

    func show(_ text: String, error: Bool) {
        banner = Banner(text: text, isError: error)
    }

    /// `sbx login` opens a browser-based OAuth flow and may prompt, so run it in Terminal.
    func openLoginInTerminal() {
        guard let path = sbxPath else { return }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("sbx-login.command")
        let body = "#!/bin/sh\n\(ShellQuote.quote(path)) login\necho\necho 'Done. Return to Sbx Control and click Refresh.'\n"
        do {
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            NSWorkspace.shared.open(script)
        } catch {
            show("Couldn't open Terminal. Run `sbx login` yourself.", error: true)
        }
    }

    // MARK: Policies

    func loadRules() async {
        loadingRules = true
        defer { loadingRules = false }
        var args = ["policy", "ls", "--json"]
        if showInactiveRules { args.append("--include-inactive") }
        guard let r = await run(args, record: false, quiet: true) else { return }
        if r.ok, let json = JSONValue.parse(r.stdout) {
            rules = Parsers.rules(from: json)
            rulesError = nil
        } else if r.ok && r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rules = []
            rulesError = nil
        } else {
            rulesError = r.ok ? "Couldn't read JSON from `sbx policy ls --json`. Showing the raw table instead." : r.errorMessage
            await loadRawRules()
        }
    }

    func loadRawRules() async {
        var args = ["policy", "ls", "--wide"]
        if showInactiveRules { args.append("--include-inactive") }
        if let r = await run(args, record: false, quiet: true) {
            rulesRaw = r.ok ? r.stdout : r.combinedOutput
        }
    }

    func addRule(_ draft: RuleDraft) async -> Bool {
        let ok = await mutate(draft.args(), success: "\(draft.decision == .allow ? "Allowed" : "Denied") \(draft.hostList.joined(separator: ", "))")
        if ok { await loadRules() }
        return ok
    }

    func removeRules(_ rules: [PolicyRule]) async {
        // Several rows can belong to one multi-host rule; remove each rule once.
        var seen = Set<[String]>()
        for rule in rules where rule.removalBlockedReason == nil {
            let args = rule.removeArgs()
            guard seen.insert(args).inserted else { continue }
            let what = rule.isPartOfGroup ? "rule \(rule.policyName ?? rule.ruleID ?? "") (\(rule.ruleSize) hosts)" : rule.resource
            await mutate(args, success: "Removed \(what)")
        }
        await loadRules()
    }

    func checkHost(_ host: String, udp: Bool) async -> CommandResult? {
        var args = ["policy", "check", "network"]
        if udp { args += ["--protocol", "udp"] }
        args.append(host)
        return await run(args, quiet: true)
    }

    func initPreset(_ preset: PolicyPreset) async {
        if await mutate(["policy", "init", preset.rawValue], success: "Network policy initialized: \(preset.title)") {
            await loadRules()
        }
    }

    func resetPolicies() async {
        if await mutate(["policy", "reset", "--force"], success: "Policies reset. Running sandboxes were stopped.", timeout: 180) {
            await refreshAll()
        }
    }

    func refreshOrgPolicy() async {
        if await mutate(["policy", "refresh"], success: "Policy refreshed") {
            await loadRules()
        }
    }

    // MARK: Settings

    func loadSettings() async {
        loadingSettings = true
        defer { loadingSettings = false }
        guard let r = await run(["settings", "ls", "--json"], record: false, quiet: true) else { return }
        if r.ok, let json = JSONValue.parse(r.stdout) {
            settings = Parsers.settings(from: json)
            settingsError = settings.isEmpty ? "`sbx settings ls --json` returned no settings." : nil
        } else {
            settingsError = r.ok ? "Couldn't read JSON from `sbx settings ls --json`." : r.errorMessage
        }
    }

    func setSetting(_ item: SettingItem, to value: String) async {
        let args: [String] = value.hasPrefix("-")
            ? ["settings", "set", "--", item.key, value]
            : ["settings", "set", item.key, value]
        if await mutate(args, success: "\(item.key) = \(value)") {
            if item.restartRequired { daemonRestartSuggested = true }
            await loadSettings()
        }
    }

    func unsetSetting(_ item: SettingItem) async {
        if await mutate(["settings", "unset", item.key], success: "\(item.key) reset to default") {
            if item.restartRequired { daemonRestartSuggested = true }
            await loadSettings()
        }
    }

    func restartDaemon() async {
        if await mutate(["daemon", "restart"], success: "Daemon restarted", timeout: 120) {
            daemonRestartSuggested = false
            await refreshAll()
        }
    }

    // MARK: Approvals

    func loadApprovals() async {
        guard let r = await run(["policy", "approval", "ls", "--json"], record: false, quiet: true) else { return }
        if r.ok {
            let text = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text == "null" {
                approvals = []
                approvalsError = nil
            } else if let json = JSONValue.parse(text) {
                approvals = Parsers.approvals(from: json)
                approvalsError = nil
            } else {
                approvalsRaw = r.stdout
                approvalsError = "Couldn't parse approvals JSON."
            }
        } else {
            // Older CLIs may not support --json here; fall back to the table.
            if let plain = await run(["policy", "approval", "ls"], record: false, quiet: true) {
                approvalsRaw = plain.combinedOutput
            }
            approvalsError = r.errorMessage
        }
    }

    /// Returns (parsed approval, raw text) for `approval inspect`.
    func inspectApproval(_ id: String) async -> (Approval?, String) {
        if let r = await run(["policy", "approval", "inspect", id, "--json"], record: false, quiet: true), r.ok,
           let json = JSONValue.parse(r.stdout) {
            return (Parsers.approval(from: json), json.prettyJSON)
        }
        let r = await run(["policy", "approval", "inspect", id], record: false, quiet: true)
        return (nil, r?.combinedOutput ?? "")
    }

    func respond(to approvalID: String, option: String) async -> Bool {
        let ok = await mutate(["policy", "approval", "respond", approvalID, "--option", option], success: "Responded to approval")
        await loadApprovals()
        if ok { await loadRules() }
        return ok
    }

    // MARK: Activity

    func loadLog(sandbox: String, limit: Int) async {
        loadingLog = true
        defer { loadingLog = false }
        var args = ["policy", "log", "--json"]
        if limit > 0 { args += ["--limit", String(limit)] }
        if !sandbox.isEmpty { args.insert(sandbox, at: 2) }
        guard let r = await run(args, record: false, quiet: true) else { return }
        let text = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.ok, text.isEmpty || text == "null" {
            logEntries = []
            logError = nil
        } else if r.ok, let json = JSONValue.parse(text) {
            logEntries = Parsers.logEntries(from: json)
            logError = nil
        } else {
            logError = r.ok ? "Couldn't parse JSON from `sbx policy log --json`." : r.errorMessage
            var plain = ["policy", "log"]
            if !sandbox.isEmpty { plain.append(sandbox) }
            logRaw = await run(plain, record: false, quiet: true)?.combinedOutput ?? ""
        }
    }

    // MARK: Sandboxes

    func loadSandboxes() async {
        if let r = await run(["ls", "--json"], record: false, quiet: true), r.ok, let json = JSONValue.parse(r.stdout) {
            sandboxes = Parsers.sandboxes(from: json)
        } else if let r = await run(["ls"], record: false, quiet: true), r.ok {
            sandboxes = Parsers.sandboxNames(fromTable: r.stdout)
        }
    }
}
