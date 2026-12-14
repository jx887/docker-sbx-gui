import SwiftUI
import SbxKit

struct CommandLogView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            ForEach(model.commandLog) { rec in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        if !rec.result.stdout.isEmpty {
                            Text(rec.result.stdout)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                        if !rec.result.stderr.isEmpty {
                            Text(rec.result.stderr)
                                .font(.caption.monospaced())
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                        if rec.result.stdout.isEmpty && rec.result.stderr.isEmpty {
                            Text("(no output)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                } label: {
                    HStack {
                        Image(systemName: rec.result.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(rec.result.ok ? .green : .red)
                        Text(rec.result.commandLine)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer()
                        if !rec.result.ok {
                            Text(rec.result.timedOut ? "timeout" : "exit \(rec.result.exitCode)")
                                .font(.caption).foregroundStyle(.red)
                        }
                        Text(String(format: "%.1fs", rec.result.duration)).font(.caption).foregroundStyle(.secondary)
                        Text(rec.date, style: .time).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contextMenu {
                    Button("Copy Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(rec.result.commandLine, forType: .string)
                    }
                }
            }
        }
        .overlay {
            if model.commandLog.isEmpty {
                ContentUnavailableView("No commands yet", systemImage: "terminal",
                                       description: Text("Every change made here runs an sbx command, and each one is listed on this page."))
            }
        }
        .navigationTitle("Command Log")
        .toolbar {
            Button {
                model.commandLog.removeAll()
            } label: {
                Label("Clear", systemImage: "trash")
            }
        }
    }
}
