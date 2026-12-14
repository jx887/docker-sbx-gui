import SwiftUI
import SbxKit

struct NetworkRulesView: View {
    @Environment(AppModel.self) private var model

    enum DecisionFilter: String, CaseIterable { case all = "All", allow = "Allow", deny = "Deny" }
    enum Mode: String, CaseIterable { case table = "Rules", raw = "CLI Output" }

    @State private var search = ""
    @State private var decisionFilter: DecisionFilter = .all
    @State private var scopeFilter = "__any__"
    @State private var mode: Mode = .table
    @State private var selection = Set<PolicyRule.ID>()
    @State private var addDraft: RuleDraft?
    @State private var confirmRemove: [PolicyRule] = []
    @State private var confirmReset = false
    @State private var showRawFor: PolicyRule?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            CheckHostBar()
                .padding(.horizontal)
                .padding(.vertical, 10)
            Divider()

            filterBar
                .padding(.horizontal)
                .padding(.vertical, 8)

            if let err = model.rulesError {
                ErrorNotice(message: err)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                if err.lowercased().contains("preset") || err.lowercased().contains("policy init") {
                    PresetPicker().padding(.horizontal).padding(.bottom, 8)
                }
            }

            switch mode {
            case .table: table
            case .raw:
                RawOutputView(text: model.rulesRaw)
                    .task(id: model.showInactiveRules) { await model.loadRawRules() }
            }
        }
        .navigationTitle("Network Rules")
        .navigationSubtitle(subtitle)
        .searchable(text: $search, placement: .toolbar, prompt: "Filter hosts")
        .toolbar { toolbar }
        .sheet(item: $addDraft) { draft in
            AddRuleSheet(draft: draft)
        }
        .sheet(item: $showRawFor) { rule in
            VStack(alignment: .leading) {
                Text(rule.resource).font(.headline)
                RawOutputView(text: rule.raw.prettyJSON)
                HStack { Spacer(); Button("Close") { showRawFor = nil }.keyboardShortcut(.defaultAction) }
            }
            .padding()
            .frame(width: 520, height: 420)
        }
        .confirmationDialog(
            removalTitle,
            isPresented: Binding(get: { !confirmRemove.isEmpty }, set: { if !$0 { confirmRemove = [] } })
        ) {
            Button("Remove", role: .destructive) {
                let targets = confirmRemove
                Task { await model.removeRules(targets); selection = [] }
            }
        } message: {
            Text(removalMessage)
        }
        .confirmationDialog("Reset all policies?", isPresented: $confirmReset) {
            Button("Reset Policies", role: .destructive) { Task { await model.resetPolicies() } }
        } message: {
            Text("Deletes every local allow/deny rule and remembered approval, restarts the sandbox daemon and stops all running sandboxes. You'll need to choose a preset again.")
        }
    }

    // MARK: Filtering

    private var scopes: [String] {
        Array(Set(model.rules.compactMap(\.sandbox))).sorted()
    }

    private var filtered: [PolicyRule] {
        model.rules.filter { r in
            switch decisionFilter {
            case .all: break
            case .allow: if !r.isAllow { return false }
            case .deny: if !r.isDeny { return false }
            }
            switch scopeFilter {
            case "__any__": break
            case "__global__": if r.sandbox != nil { return false }
            default: if r.sandbox != scopeFilter { return false }
            }
            if !search.isEmpty {
                let q = search.lowercased()
                return r.resource.lowercased().contains(q)
                    || (r.sandbox?.lowercased().contains(q) ?? false)
                    || (r.policyName?.lowercased().contains(q) ?? false)
            }
            return true
        }
    }

    private var subtitle: String {
        let rules = Set(model.rules.map { $0.ruleID ?? $0.id }).count
        let hosts = model.rules.count
        return hosts == rules ? "\(rules) rule\(rules == 1 ? "" : "s")" : "\(hosts) hosts in \(rules) rules"
    }

    /// Distinct underlying rules among the rows queued for removal.
    private var removalGroups: [PolicyRule] {
        var seen = Set<String>()
        return confirmRemove.filter { seen.insert($0.ruleID ?? $0.id).inserted }
    }

    private var removalTitle: String {
        let groups = removalGroups
        if groups.count == 1, let r = groups.first {
            return r.isPartOfGroup
                ? "Remove the entire rule \"\(r.policyName ?? r.ruleID ?? "")\"?"
                : "Remove the rule for \(r.resource)?"
        }
        return "Remove \(groups.count) rules?"
    }

    private var removalMessage: String {
        let grouped = removalGroups.filter(\.isPartOfGroup)
        var text = "Changes take effect immediately for running sandboxes."
        if !grouped.isEmpty {
            let hosts = grouped.map(\.ruleSize).reduce(0, +)
            text = "This removes \(hosts) hosts, not just the selected ones. Built-in rules can only be restored with Reset All Policies. To block a single host, use Block This Host instead.\n\n" + text
        }
        return text
    }

    private var selectedRules: [PolicyRule] {
        model.rules.filter { selection.contains($0.id) }
    }

    private var filterBar: some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            Picker("", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .fixedSize()

            if mode == .table {
                Picker("", selection: $decisionFilter) {
                    ForEach(DecisionFilter.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .fixedSize()

                Picker("Scope", selection: $scopeFilter) {
                    Text("Any scope").tag("__any__")
                    Text("All sandboxes (global)").tag("__global__")
                    if !scopes.isEmpty { Divider() }
                    ForEach(scopes, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
            }

            Spacer()

            Toggle("Show inactive", isOn: $model.showInactiveRules)
                .toggleStyle(.checkbox)
                .help("Include rules hidden by organization governance")
                .onChange(of: model.showInactiveRules) { Task { await model.loadRules() } }
        }
    }

    // MARK: Table

    private var table: some View {
        Table(filtered, selection: $selection) {
            TableColumn("Decision") { r in
                DecisionBadge(text: r.decision, allow: r.isAllow, deny: r.isDeny)
            }
            .width(min: 60, ideal: 70, max: 80)

            TableColumn("Host / Resource") { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.resource).font(.body.monospaced()).lineLimit(2).help(r.resource)
                    if r.isHTTP {
                        Text(r.httpSummary).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
            .width(min: 180, ideal: 300)

            TableColumn("Scope") { r in
                if let s = r.sandbox {
                    Label(s, systemImage: "shippingbox").lineLimit(1)
                } else {
                    Text("All sandboxes").foregroundStyle(.secondary)
                }
            }
            .width(min: 90, ideal: 130)

            TableColumn("Protocol") { r in
                Text(r.protocols ?? "—").foregroundStyle(r.protocols == nil ? .tertiary : .primary)
            }
            .width(min: 50, ideal: 70)

            TableColumn("Origin") { r in
                HStack(spacing: 4) {
                    if let s = r.source { Tag(text: s, color: s.lowercased().contains("org") ? .purple : s.lowercased().contains("kit") ? .blue : .secondary) }
                    if let c = r.createdVia { Tag(text: c) }
                    if let st = r.status, !["active", "true", "enabled"].contains(st.lowercased()) { Tag(text: st, color: .orange) }
                }
            }
            .width(min: 90, ideal: 150)

            TableColumn("Rule") { r in
                HStack(spacing: 4) {
                    Text(r.policyName ?? "").foregroundStyle(.secondary).lineLimit(1)
                    if r.isPartOfGroup {
                        Text("\(r.ruleSize) hosts").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .help(r.ruleID.map { "Rule ID: \($0)" } ?? "")
            }
            .width(min: 80, ideal: 190)
        }
        .contextMenu(forSelectionType: PolicyRule.ID.self) { ids in
            let rules = model.rules.filter { ids.contains($0.id) }
            if let r = rules.first, rules.count == 1 {
                if r.isAllow {
                    Button("Block This Host…") { addDraft = RuleDraft(decision: .deny, hosts: r.resource, sandbox: r.sandbox ?? "") }
                } else {
                    Button("Allow This Host…") { addDraft = RuleDraft(decision: .allow, hosts: r.resource, sandbox: r.sandbox ?? "") }
                }
                Button("Show JSON") { showRawFor = r }
                Button("Copy Remove Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString((["sbx"] + r.removeArgs()).map(ShellQuote.quote).joined(separator: " "), forType: .string)
                }
                Divider()
            }
            let removable = rules.filter { $0.removalBlockedReason == nil }
            let groupCount = Set(removable.map { $0.ruleID ?? $0.id }).count
            Button(removeMenuTitle(removable, groups: groupCount), role: .destructive) {
                confirmRemove = removable
            }
            .disabled(removable.isEmpty)
            if let reason = rules.compactMap(\.removalBlockedReason).first, removable.isEmpty {
                Text(reason)
            }
        }
        .onDeleteCommand {
            let removable = selectedRules.filter { $0.removalBlockedReason == nil }
            if !removable.isEmpty { confirmRemove = removable }
        }
        .overlay {
            if model.rules.isEmpty && model.rulesError == nil {
                if model.loadingRules {
                    ProgressView()
                } else {
                    ContentUnavailableView {
                        Label("No rules", systemImage: "network")
                    } description: {
                        Text("No network rules yet. Choose a preset or add a rule.")
                    } actions: {
                        PresetPicker()
                    }
                }
            }
        }
    }

    private func removeMenuTitle(_ rows: [PolicyRule], groups: Int) -> String {
        if groups == 1, let r = rows.first, r.isPartOfGroup {
            return "Remove Entire Rule (\(r.ruleSize) hosts)…"
        }
        return groups <= 1 ? "Remove Rule…" : "Remove \(groups) Rules…"
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Section("Initial preset (only before one is set)") {
                    ForEach(PolicyPreset.allCases) { p in
                        Button(p.title) { Task { await model.initPreset(p) } }
                    }
                }
                Button("Refresh Organization Policy") { Task { await model.refreshOrgPolicy() } }
                Divider()
                Button("Reset All Policies…", role: .destructive) { confirmReset = true }
            } label: {
                Label("Policy", systemImage: "shield.lefthalf.filled")
            }
            .help("Presets and reset")

            Button {
                let removable = selectedRules.filter { $0.removalBlockedReason == nil }
                confirmRemove = removable
            } label: {
                Label("Remove", systemImage: "minus")
            }
            .disabled(selectedRules.allSatisfy { $0.removalBlockedReason != nil })
            .help(selectedRules.compactMap(\.removalBlockedReason).first ?? "Remove selected rules")

            Button {
                addDraft = RuleDraft()
            } label: {
                Label("Add Rule", systemImage: "plus")
            }
            .help("Add an allow or deny rule")

            Button {
                Task { await model.loadRules(); if mode == .raw { await model.loadRawRules() } }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(model.loadingRules)
        }
    }
}

extension RuleDraft: Identifiable {
    public var id: String { "\(decision.rawValue)|\(hosts)|\(sandbox)" }
}

struct PresetPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            ForEach(PolicyPreset.allCases) { p in
                Button {
                    Task { await model.initPreset(p) }
                } label: {
                    Text(p.title)
                }
                .help(p.detail)
                .buttonStyle(.bordered)
            }
        }
        .disabled(model.busy)
    }
}

struct CheckHostBar: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var udp = false
    @State private var result: CommandResult?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                TextField("Check a host, e.g. api.anthropic.com or example.com:443", text: $host)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(check)
                Toggle("UDP", isOn: $udp).toggleStyle(.checkbox)
                Button("Check", action: check)
                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || checking)
            }
            if let r = result {
                HStack(alignment: .top, spacing: 6) {
                    let text = r.combinedOutput.isEmpty ? (r.ok ? "Allowed" : r.errorMessage) : r.combinedOutput
                    let denied = !r.ok || text.lowercased().contains("deny") || text.lowercased().contains("block")
                    Image(systemName: denied ? "xmark.shield.fill" : "checkmark.shield.fill")
                        .foregroundStyle(denied ? .red : .green)
                    Text(text)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Spacer()
                    Button { result = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                Text("Checks the host only. A specific HTTP method or path may still be denied.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func check() {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        checking = true
        Task {
            result = await model.checkHost(h, udp: udp)
            checking = false
        }
    }
}

struct AddRuleSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: RuleDraft
    @State private var showHTTP = false
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Picker("Decision", selection: $draft.decision) {
                    Text("Allow").tag(RuleDraft.Decision.allow)
                    Text("Deny").tag(RuleDraft.Decision.deny)
                }
                .pickerStyle(.segmented)
                .onChange(of: draft.decision) { draft.applyProtocolDefaults() }

                Section {
                    TextField("Hosts", text: $draft.hosts, prompt: Text("api.example.com, *.npmjs.org"), axis: .vertical)
                        .font(.body.monospaced())
                        .lineLimit(1...4)
                } header: {
                    Text("Hosts")
                } footer: {
                    Text("Comma or space separated. `*.example.com` matches subdomains, `**` matches every host. IPs and CIDR ranges also work. Add `:port` for UDP.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Scope") {
                    SandboxField(text: $draft.sandbox)
                }

                Section {
                    HStack {
                        Toggle("TCP", isOn: $draft.tcp)
                        Toggle("UDP", isOn: $draft.udp)
                    }
                    .toggleStyle(.checkbox)
                    if draft.udp {
                        Text("UDP egress is experimental. Enable `platform.allowExperimentalFeatures` and `feature.udp-egress` in Settings.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Protocol")
                }

                Section {
                    DisclosureGroup("Restrict to HTTP methods / paths", isExpanded: $showHTTP) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                ForEach(RuleDraft.httpMethods, id: \.self) { m in
                                    Toggle(m, isOn: Binding(
                                        get: { draft.methods.contains(m) },
                                        set: { on in if on { draft.methods.insert(m) } else { draft.methods.remove(m) } }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .font(.caption.monospaced())
                                }
                            }
                            TextField("Path glob", text: $draft.path, prompt: Text("/v1/**"))
                                .font(.body.monospaced())
                            TextField("Query parameters", text: $draft.queries, prompt: Text("one name=value per line"), axis: .vertical)
                                .font(.body.monospaced())
                                .lineLimit(1...4)
                        }
                        .padding(.top, 4)
                    }
                }
            }
            .formStyle(.grouped)

            VStack(alignment: .leading, spacing: 8) {
                if let err = draft.validationError, !draft.hosts.isEmpty {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
                Text((["sbx"] + draft.args()).map(ShellQuote.quote).joined(separator: " "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(draft.decision == .allow ? "Allow" : "Deny") {
                        saving = true
                        Task {
                            if await model.addRule(draft) { dismiss() }
                            saving = false
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(draft.decision == .allow ? .accentColor : .red)
                    .disabled(draft.validationError != nil || saving)
                }
            }
            .padding()
        }
        .frame(width: 560, height: 600)
        .onAppear { showHTTP = !draft.methods.isEmpty || !draft.path.isEmpty }
    }
}
