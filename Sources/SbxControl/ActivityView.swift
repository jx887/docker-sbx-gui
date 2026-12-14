import SwiftUI
import SbxKit

struct ActivityView: View {
    @Environment(AppModel.self) private var model

    enum Filter: String, CaseIterable { case all = "All", blocked = "Blocked", allowed = "Allowed" }

    @State private var sandbox = ""
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var autoRefresh = true
    @State private var selection = Set<LogEntry.ID>()
    @State private var draft: RuleDraft?

    private var filtered: [LogEntry] {
        model.logEntries.filter { e in
            switch filter {
            case .all: break
            case .blocked: if !e.isBlocked { return false }
            case .allowed: if e.isBlocked { return false }
            }
            return search.isEmpty || e.host.lowercased().contains(search.lowercased())
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .fixedSize()

                Text("Sandbox:").foregroundStyle(.secondary)
                SandboxField(text: $sandbox)
                    .frame(maxWidth: 240)
                    .onSubmit { Task { await reload() } }

                Spacer()
                Toggle("Auto-refresh", isOn: $autoRefresh).toggleStyle(.checkbox)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            if let err = model.logError {
                ErrorNotice(message: err).padding(.horizontal).padding(.bottom, 8)
                RawOutputView(text: model.logRaw)
            } else {
                Table(filtered, selection: $selection) {
                    TableColumn("Result") { e in
                        DecisionBadge(text: e.decision, allow: !e.isBlocked && e.decision != "?", deny: e.isBlocked)
                    }
                    .width(min: 60, ideal: 75, max: 90)
                    TableColumn("Host") { e in
                        Text(e.host).font(.body.monospaced()).help(e.host)
                    }
                    .width(min: 160, ideal: 260)
                    TableColumn("Matched Rule") { e in Text(e.rule ?? "—").foregroundStyle(.secondary) }
                    TableColumn("Proxy") { e in Text(e.proxy ?? "—").foregroundStyle(.secondary) }
                        .width(min: 50, ideal: 70)
                    TableColumn("Requests") { e in Text(e.count ?? "—").monospacedDigit() }
                        .width(min: 50, ideal: 70)
                    TableColumn("Sandbox") { e in Text(e.sandbox ?? "—").foregroundStyle(.secondary) }
                        .width(min: 60, ideal: 110)
                    TableColumn("Last Seen") { e in Text(e.lastSeen ?? "—").foregroundStyle(.secondary) }
                        .width(min: 60, ideal: 140)
                }
                .contextMenu(forSelectionType: LogEntry.ID.self) { ids in
                    let entries = model.logEntries.filter { ids.contains($0.id) }
                    let hosts = Array(Set(entries.map(\.hostForRule))).sorted().joined(separator: ", ")
                    let scope = entries.count == 1 ? (entries.first?.sandbox ?? sandbox) : sandbox
                    Button("Allow \(entries.count == 1 ? hosts : "\(entries.count) Hosts")…") {
                        draft = RuleDraft(decision: .allow, hosts: hosts, sandbox: scope)
                    }
                    Button("Deny \(entries.count == 1 ? hosts : "\(entries.count) Hosts")…") {
                        draft = RuleDraft(decision: .deny, hosts: hosts, sandbox: scope)
                    }
                }
                .overlay {
                    if model.logEntries.isEmpty && !model.loadingLog {
                        ContentUnavailableView("No activity", systemImage: "list.bullet.rectangle",
                                               description: Text("Network requests made by sandboxes appear here."))
                    }
                }
            }
        }
        .navigationTitle("Activity")
        .navigationSubtitle("\(filtered.filter(\.isBlocked).count) blocked")
        .searchable(text: $search, placement: .toolbar, prompt: "Filter hosts")
        .toolbar {
            Button {
                let entries = model.logEntries.filter { selection.contains($0.id) }
                guard !entries.isEmpty else { return }
                draft = RuleDraft(decision: .allow,
                                  hosts: Array(Set(entries.map(\.hostForRule))).sorted().joined(separator: ", "),
                                  sandbox: entries.count == 1 ? (entries.first?.sandbox ?? sandbox) : sandbox)
            } label: {
                Label("Allow Selected", systemImage: "checkmark.shield")
            }
            .disabled(selection.isEmpty)
            .help("Create an allow rule for the selected hosts")

            Button {
                Task { await reload() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        }
        .sheet(item: $draft) { d in AddRuleSheet(draft: d) }
        .task(id: "\(sandbox)|\(autoRefresh)") {
            await reload()
            while autoRefresh && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { break }
                await reload()
            }
        }
    }

    private func reload() async {
        await model.loadLog(sandbox: sandbox.trimmingCharacters(in: .whitespaces), limit: 0)
    }
}
