import AppKit
import SwiftUI
import SbxKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run`) rather than a .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct SbxControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("Sbx Control") {
            RootView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 600)
                .task { await model.locate() }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") { Task { await model.refreshAll() } }
                    .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case network, approvals, activity, settings, commands
    var id: String { rawValue }

    var title: String {
        switch self {
        case .network: "Network Rules"
        case .approvals: "Approvals"
        case .activity: "Activity"
        case .settings: "Settings"
        case .commands: "Command Log"
        }
    }

    var icon: String {
        switch self {
        case .network: "network.badge.shield.half.filled"
        case .approvals: "hand.raised"
        case .activity: "list.bullet.rectangle"
        case .settings: "gearshape.2"
        case .commands: "terminal"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.locating && model.sbxPath == nil {
            ProgressView("Looking for the sbx CLI…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.sbxPath == nil {
            SetupView()
        } else {
            MainView()
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    // `-initialSection approvals` on the command line opens a specific page.
    @State private var selection: SidebarItem? =
        UserDefaults.standard.string(forKey: "initialSection").flatMap(SidebarItem.init(rawValue:)) ?? .network

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Permissions") {
                    row(.network)
                    row(.approvals).badge(model.approvals.count)
                    row(.activity)
                }
                Section("Configuration") {
                    row(.settings)
                }
                Section("Diagnostics") {
                    row(.commands)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) { SidebarFooter() }
        } detail: {
            Group {
                switch selection ?? .network {
                case .network: NetworkRulesView()
                case .approvals: ApprovalsView()
                case .activity: ActivityView()
                case .settings: SettingsView()
                case .commands: CommandLogView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top) {
                if model.needsLogin { SignInCallout() }
            }
        }
        .overlay(alignment: .bottom) { BannerView() }
        .task {
            // Keep the approvals badge current without spamming the command log.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                await model.loadApprovals()
            }
        }
    }

    private func row(_ item: SidebarItem) -> some View {
        Label(item.title, systemImage: item.icon).tag(item)
    }
}

struct SignInCallout: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.exclamationmark").font(.title3).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Not signed in to Docker").font(.headline)
                Text("Policies, approvals and activity need you to sign in. Some settings show as unavailable until you do.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Sign In…") { model.openLoginInTerminal() }
                .buttonStyle(.borderedProminent)
            Button("Refresh") { Task { await model.refreshAll() } }
        }
        .padding(10)
        .background(.orange.opacity(0.12))
    }
}

struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.daemonRestartSuggested {
                Button {
                    Task { await model.restartDaemon() }
                } label: {
                    Label("Restart daemon to apply", systemImage: "arrow.clockwise.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .disabled(model.busy)
            }
            if let v = model.version {
                Text(v).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if let p = model.sbxPath {
                Text(p).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                    .help(p)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 18) {
            Label("Docker Sandboxes CLI not found", systemImage: "exclamationmark.triangle.fill")
                .font(.title2.bold())
                .foregroundStyle(.orange)

            Text("Sbx Control is a front end for the `sbx` command-line tool. Install it with Homebrew, then sign in:")
            CopyableCommand("brew trust docker/tap && brew install docker/tap/sbx")
            CopyableCommand("sbx login")
            Text("Requires macOS 14+ on Apple silicon. Docker Desktop isn't required.")
                .font(.callout).foregroundStyle(.secondary)

            Divider()

            Text("Already installed somewhere else?").font(.headline)
            HStack {
                TextField("/path/to/sbx", text: $model.customPath)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                Button("Choose…") { choose() }
            }
            if !model.customPath.isEmpty && !SbxLocator.isExecutable((model.customPath as NSString).expandingTildeInPath) {
                Text("That path isn't an executable file.").font(.caption).foregroundStyle(.red)
            }

            HStack {
                Button("Try Again") { Task { await model.locate() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                if model.locating { ProgressView().controlSize(.small) }
            }
        }
        .padding(40)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        panel.message = "Select the sbx executable"
        if panel.runModal() == .OK, let url = panel.url {
            model.customPath = url.path
            Task { await model.locate() }
        }
    }
}
