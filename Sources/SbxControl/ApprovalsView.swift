import SwiftUI
import SbxKit

struct ApprovalsView: View {
    @Environment(AppModel.self) private var model
    @State private var selectedID: String?

    var body: some View {
        HSplitView {
            List(model.approvals, selection: $selectedID) { a in
                VStack(alignment: .leading, spacing: 3) {
                    Text(a.summary).lineLimit(2)
                    HStack(spacing: 6) {
                        if let s = a.sandbox { Label(s, systemImage: "shippingbox").font(.caption) }
                        if let k = a.kind { Tag(text: k) }
                        if let c = a.created { Text(c).font(.caption2).foregroundStyle(.secondary) }
                    }
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
                .tag(a.id)
            }
            .frame(minWidth: 260, idealWidth: 320)
            .overlay {
                if model.approvals.isEmpty {
                    ContentUnavailableView {
                        Label("No pending approvals", systemImage: "hand.thumbsup")
                    } description: {
                        Text("When a sandbox requests access your policy doesn't cover yet, the request appears here. Checked every 5 seconds while this page is open.")
                    }
                }
            }

            Group {
                if let id = selectedID, let approval = model.approvals.first(where: { $0.id == id }) {
                    ApprovalDetail(approval: approval)
                        .id(approval.id)
                } else if let err = model.approvalsError {
                    VStack(alignment: .leading) {
                        ErrorNotice(message: err)
                        RawOutputView(text: model.approvalsRaw)
                    }
                    .padding()
                } else {
                    Text("Select an approval").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Approvals")
        .navigationSubtitle(model.approvals.isEmpty ? "None pending" : "\(model.approvals.count) pending")
        .toolbar {
            Button {
                Task { await model.loadApprovals() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        }
        .onChange(of: model.approvals.map(\.id), initial: true) { _, ids in
            if selectedID == nil || !ids.contains(selectedID!) { selectedID = ids.first }
        }
        .task {
            while !Task.isCancelled {
                await model.loadApprovals()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

struct ApprovalDetail: View {
    @Environment(AppModel.self) private var model
    let approval: Approval

    @State private var inspected: Approval?
    @State private var rawText = ""
    @State private var manualOption = ""
    @State private var responding = false

    private var options: [ApprovalOption] {
        let fromInspect = inspected?.options ?? []
        return fromInspect.isEmpty ? approval.options : fromInspect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(approval.summary).font(.title3.bold()).textSelection(.enabled)
            HStack {
                if let s = approval.sandbox { Label(s, systemImage: "shippingbox") }
                Text("ID: \(approval.id)").font(.caption.monospaced()).textSelection(.enabled)
            }
            .foregroundStyle(.secondary)

            Text("Respond").font(.headline)
            if options.isEmpty {
                Text("The CLI didn't return structured options. Read the details below and enter an option ID.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    TextField("Option ID", text: $manualOption).textFieldStyle(.roundedBorder)
                    Button("Send") { respond(manualOption) }
                        .disabled(manualOption.isEmpty || responding)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(options) { opt in
                        Button {
                            respond(opt.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(opt.label).frame(maxWidth: .infinity, alignment: .leading)
                                if let d = opt.detail {
                                    Text(d).font(.caption).foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .tint(tint(for: opt))
                        .disabled(responding)
                    }
                }
            }
            Text("A persistent grant covers matching requests from this sandbox. Retry the blocked operation afterwards. Dismissing doesn't grant access.")
                .font(.caption).foregroundStyle(.secondary)

            Text("Details").font(.headline)
            RawOutputView(text: rawText.isEmpty ? approval.raw.prettyJSON : rawText)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .padding()
        .task {
            let (parsed, raw) = await model.inspectApproval(approval.id)
            inspected = parsed
            rawText = raw
        }
    }

    private func tint(for opt: ApprovalOption) -> Color? {
        let s = (opt.id + " " + opt.label).lowercased()
        if s.contains("deny") || s.contains("block") || s.contains("reject") { return .red }
        if s.contains("dismiss") || s.contains("ignore") || s.contains("cancel") { return nil }
        if s.contains("allow") || s.contains("approve") || s.contains("grant") { return .green }
        return nil
    }

    private func respond(_ option: String) {
        responding = true
        Task {
            _ = await model.respond(to: approval.id, option: option)
            responding = false
        }
    }
}
