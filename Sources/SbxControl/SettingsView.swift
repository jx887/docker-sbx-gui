import SwiftUI
import SbxKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var onlyOverrides = false

    private var filtered: [SettingItem] {
        model.settings.filter { s in
            if onlyOverrides && !(s.isOverridden || s.isFromEnvironment) { return false }
            guard !search.isEmpty else { return true }
            let q = search.lowercased()
            return s.key.lowercased().contains(q) || (s.description?.lowercased().contains(q) ?? false)
        }
    }

    private var groups: [(String, [SettingItem])] {
        Dictionary(grouping: filtered, by: \.group)
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value.sorted { $0.key < $1.key }) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let err = model.settingsError {
                ErrorNotice(message: err).padding()
            }
            Form {
                ForEach(groups, id: \.0) { group, items in
                    Section(Self.groupTitle(group)) {
                        ForEach(items) { item in
                            SettingRow(item: item)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .overlay {
                if model.settings.isEmpty && model.loadingSettings { ProgressView() }
            }
        }
        .navigationTitle("Settings")
        .navigationSubtitle("\(model.settings.filter(\.isOverridden).count) overridden")
        .searchable(text: $search, placement: .toolbar, prompt: "Search settings")
        .toolbar {
            Toggle(isOn: $onlyOverrides) {
                Label("Changed only", systemImage: "line.3.horizontal.decrease.circle")
            }
            .help("Show only settings changed from their defaults")

            Button {
                Task { await model.restartDaemon() }
            } label: {
                Label("Restart Daemon", systemImage: "arrow.triangle.2.circlepath")
            }
            .help("sbx daemon restart: needed for some settings to take effect")
            .disabled(model.busy)

            Button {
                Task { await model.loadSettings() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        }
    }

    static func groupTitle(_ g: String) -> String {
        let names: [String: String] = [
            "browser": "Browser", "clipboard": "Clipboard", "claude": "Claude Code",
            "env": "Environment", "mounts": "Mounts", "sandbox": "Sandbox", "ssh": "SSH",
            "clone": "Git Clone", "platform": "Platform & Images", "kit": "Kits",
            "secret": "Secrets", "model": "Model Service", "mcp": "MCP", "daemon": "Daemon",
            "telemetry": "Telemetry", "diagnostics": "Diagnostics", "egress": "Egress",
            "proxy": "Proxy", "no_proxy": "Proxy Exclusions", "tls": "TLS", "skills": "Skills",
            "feature": "Experimental Features",
        ]
        return names[g] ?? g.capitalized
    }
}

struct SettingRow: View {
    @Environment(AppModel.self) private var model
    let item: SettingItem
    @State private var text = ""
    @FocusState private var focused: Bool

    private var dirty: Bool { text != item.editableText }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.key).font(.body.monospaced())
                    if item.isOverridden { Tag(text: "changed", color: .blue) }
                    if item.isFromEnvironment { Tag(text: "env var", color: .purple) }
                    if item.restartRequired { Tag(text: "restart", color: .orange).help("Requires sbx daemon restart") }
                    if item.isUnavailable { Tag(text: "unavailable", color: .red) }
                }
                if let d = item.description {
                    Text(d).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if item.isUnavailable, let err = item.error {
                    Text(err).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                if let env = item.envVar {
                    Text("Env: \(env)").font(.caption2.monospaced()).foregroundStyle(.tertiary)
                }
                if item.isFromEnvironment {
                    Text("Set by an environment variable, which overrides anything saved here.")
                        .font(.caption).foregroundStyle(.purple)
                }
                if let def = item.defaultText, item.isOverridden {
                    Text("Default: \(def.isEmpty ? "(empty)" : def)").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if item.isUnavailable {
                Text("—").foregroundStyle(.tertiary)
            } else {
                editor
                    .disabled(model.busy)
            }

            Menu {
                Button("Reset to Default") { Task { await model.unsetSetting(item) } }
                    .disabled(!item.isOverridden)
                Button("Copy Key") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.key, forType: .string)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 2)
        .onAppear { text = item.editableText }
        .onChange(of: item.editableText) { _, new in if !focused { text = new } }
    }

    @ViewBuilder
    private var editor: some View {
        switch item.kind {
        case .bool:
            Toggle("", isOn: Binding(
                get: { item.boolValue },
                set: { new in Task { await model.setSetting(item, to: new ? "true" : "false") } }
            ))
            .labelsHidden()
            .toggleStyle(.switch)

        case .string where !item.choices.isEmpty:
            Picker("", selection: Binding(
                get: { item.editableText },
                set: { new in
                    Task {
                        if new.isEmpty { await model.unsetSetting(item) } else { await model.setSetting(item, to: new) }
                    }
                }
            )) {
                ForEach(item.choices, id: \.self) { c in
                    Text(c.isEmpty ? "(not set)" : c).tag(c)
                }
                if !item.choices.contains(item.editableText) {
                    Text(item.editableText).tag(item.editableText)
                }
            }
            .labelsHidden()
            .fixedSize()

        default:
            HStack(spacing: 6) {
                TextField("", text: $text, prompt: Text(item.defaultText.flatMap { $0.isEmpty ? nil : $0 } ?? "not set"))
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .frame(width: item.kind == .json ? 260 : (item.kind == .string ? 220 : 90))
                    .focused($focused)
                    .onSubmit(save)
                if dirty {
                    Button("Save", action: save).buttonStyle(.borderedProminent).controlSize(.small)
                    Button { text = item.editableText } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless)
                        .help("Discard changes")
                }
            }
        }
    }

    private func save() {
        guard dirty else { return }
        let value = text.trimmingCharacters(in: .whitespaces)
        if item.kind == .json, JSONValue.parse(value) == nil, !value.isEmpty {
            model.show("\(item.key) expects valid JSON, e.g. [\"docker.io/\"]", error: true)
            return
        }
        Task {
            // Clearing a field whose default is empty is the same as removing the override.
            if value.isEmpty && (item.defaultText ?? "").isEmpty {
                await model.unsetSetting(item)
            } else {
                await model.setSetting(item, to: value)
            }
        }
    }
}
