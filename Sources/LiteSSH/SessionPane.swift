import AppKit
import SwiftUI
import SwiftTerm

struct SessionPane<SessionMenu: View>: View {
    @ObservedObject var session: SSHSession
    let selected: Bool
    let reconnect: () -> Void
    @ViewBuilder let menu: () -> SessionMenu
    @AppStorage("terminalFontSize") private var fontSize = 13
    @State private var receivingDrop = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(WorkspaceTheme.divider).frame(height: 1)
            terminal
            Rectangle().fill(WorkspaceTheme.divider).frame(height: 1)
            status
        }
        .background(Color(nsColor: WorkspaceTheme.terminal))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(WorkspaceTheme.divider).allowsHitTesting(false))
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal")
                .foregroundStyle(WorkspaceTheme.accent)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .background(WorkspaceTheme.field, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)

            Text(session.profile.displayName)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            if session.profile.displayTarget != session.profile.displayName {
                Text(session.profile.displayTarget)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceTheme.secondary)
                    .lineLimit(1)
                    .help(session.profile.displayTarget)
            }
            Spacer()
            if session.disconnected {
                Button("重新连接", action: reconnect).buttonStyle(.bordered)
            }
            IconButton(icon: "magnifyingglass", title: "在终端中查找", action: session.findInTerminal)
            Menu {
                Button("增大字号") { fontSize = min(24, fontSize + 1) }.disabled(fontSize >= 24)
                Button("减小字号") { fontSize = max(10, fontSize - 1) }.disabled(fontSize <= 10)
                Button("还原默认字号") { fontSize = 13 }.disabled(fontSize == 13)
                Divider()
                menu()
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(WorkspaceTheme.secondary)
            .help("会话操作")
            .accessibilityLabel("会话操作")
        }
        .padding(.horizontal, 11)
        .frame(height: 42)
        .background(WorkspaceTheme.sidebar)
    }

    private var terminal: some View {
        TerminalHost(terminal: session.terminal, selected: selected, fontSize: CGFloat(fontSize))
            .padding(4)
            .dropDestination(for: URL.self) { files, _ in
                receivingDrop = false
                guard selected else { return false }
                return session.dropFiles(files)
            } isTargeted: { receivingDrop = $0 }
            .overlay {
                if selected && receivingDrop && session.canAcceptDroppedFiles {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(WorkspaceTheme.accent.opacity(0.12))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(
                            WorkspaceTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                        ))
                        .overlay {
                            Label("松开以上传", systemImage: "arrow.up.doc")
                                .font(.headline)
                                .padding(16)
                                .background(WorkspaceTheme.sidebar, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .padding(4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var status: some View {
        VStack(spacing: 0) {
            if session.waitingFor != nil || session.transferring || session.directUploadStarting {
                transferTray
                Rectangle().fill(WorkspaceTheme.divider).frame(height: 1)
            }
            HStack(spacing: 7) {
                Circle()
                    .fill(session.disconnected ? WorkspaceTheme.secondary : WorkspaceTheme.accent)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(session.connectionStatus)
                Spacer()
                if session.waitingFor == nil && !session.transferring && !session.transferStatus.isEmpty {
                    Text(session.transferStatus)
                        .lineLimit(1)
                        .help(session.transferStatus)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(WorkspaceTheme.secondary)
            .padding(.horizontal, 12)
            .frame(height: 27)
            .background(WorkspaceTheme.sidebar)
        }
    }

    private var transferTray: some View {
        HStack(spacing: 11) {
            if session.transferring || session.directUploadStarting {
                ProgressView().controlSize(.small)
                    .frame(width: 30)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: session.waitingFor == .remoteSends ? "arrow.down.to.line" : "arrow.up.to.line")
                    .foregroundStyle(WorkspaceTheme.progress)
                    .frame(width: 30, height: 30)
                    .background(WorkspaceTheme.progress.opacity(0.11), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.transferStatus)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if session.waitingFor == .remoteReceives {
                    Text("也可将文件拖入终端")
                        .font(.caption)
                        .foregroundStyle(WorkspaceTheme.secondary)
                }
            }
            Spacer(minLength: 8)
            if let direction = session.waitingFor {
                Button(direction == .remoteSends ? "选择下载目录…" : "选择上传文件…",
                       action: session.chooseTransferFiles)
                    .buttonStyle(.borderedProminent)
            }
            Button("取消传输", action: session.cancelTransfer)
                .buttonStyle(.bordered)
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .frame(minHeight: 50)
        .background(WorkspaceTheme.panel)
    }
}

private struct TerminalHost: NSViewRepresentable {
    let terminal: TerminalView
    let selected: Bool
    let fontSize: CGFloat

    final class Coordinator {
        var selected = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TerminalView { terminal }

    func updateNSView(_ view: TerminalView, context: Context) {
        if view.font.pointSize != fontSize {
            view.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }
        let needsFocus = selected && !context.coordinator.selected
        let coordinator = context.coordinator
        coordinator.selected = selected
        if needsFocus {
            DispatchQueue.main.async { [weak view, weak coordinator] in
                guard let view, coordinator?.selected == true else { return }
                view.window?.makeFirstResponder(view)
            }
        }
    }
}
