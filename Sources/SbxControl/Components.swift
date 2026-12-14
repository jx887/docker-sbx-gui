import AppKit
import SwiftUI
import SbxKit

struct BannerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let banner = model.banner {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: banner.isError ? "xmark.octagon.fill" : "checkmark.circle.fill")
                    .foregroundStyle(banner.isError ? .red : .green)
                Text(banner.text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    model.banner = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
            }
            .padding(12)
            .frame(maxWidth: 640)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(banner.isError ? Color.red.opacity(0.4) : Color.green.opacity(0.4)))
            .shadow(radius: 8, y: 2)
            .padding(16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: banner.id) {
                // Errors stay until dismissed; successes fade out.
                guard !banner.isError else { return }
                try? await Task.sleep(for: .seconds(4))
                if model.banner?.id == banner.id { withAnimation { model.banner = nil } }
            }
        }
    }
}

struct DecisionBadge: View {
    let text: String
    let allow: Bool
    let deny: Bool

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }

    private var color: Color { allow ? .green : deny ? .red : .secondary }
}

struct Tag: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .overlay(Capsule().strokeBorder(color.opacity(0.5)))
    }
}

struct CopyableCommand: View {
    let command: String
    init(_ command: String) { self.command = command }

    var body: some View {
        HStack {
            Text(command)
                .font(.body.monospaced())
                .textSelection(.enabled)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy")
        }
        .padding(8)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
    }
}

struct RawOutputView: View {
    let text: String

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            Text(text.isEmpty ? "(no output)" : text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

struct ErrorNotice: View {
    let message: String

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout).textSelection(.enabled)
            Spacer()
        }
        .padding(10)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Text field with a dropdown of known sandboxes; empty means "all sandboxes".
struct SandboxField: View {
    @Environment(AppModel.self) private var model
    @Binding var text: String
    var placeholder = "All sandboxes"

    var body: some View {
        HStack(spacing: 4) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
            Menu {
                Button("All sandboxes") { text = "" }
                if !model.sandboxes.isEmpty { Divider() }
                ForEach(model.sandboxes) { sb in
                    Button {
                        text = sb.name
                    } label: {
                        Text(sb.status.map { "\(sb.name)  (\($0))" } ?? sb.name)
                    }
                }
            } label: {
                Image(systemName: "shippingbox")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Pick a sandbox")
        }
    }
}
