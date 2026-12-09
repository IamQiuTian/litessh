import AppKit
import LiteSSHCore
import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @State private var editing: SessionProfile?
    @State private var removing: SessionProfile?

    var body: some View {
        HSplitView {
            if sidebarVisible {
                ConnectionSidebar(workspace: workspace, add: newProfile, edit: { editing = $0 }, remove: { removing = $0 })
                    .frame(minWidth: 196, idealWidth: 242, maxWidth: 320)
            }
            VStack(spacing: 0) {
                toolbar
                Rectangle().fill(WorkspaceTheme.divider).frame(height: 1)
                if workspace.sessions.isEmpty {
                    emptyState
                } else {
                    tabBar
                    terminals
                }
            }
            .frame(minWidth: 530, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(WorkspaceTheme.chrome)
        .foregroundStyle(WorkspaceTheme.text)
        .tint(WorkspaceTheme.accent)
        .sheet(isPresented: $workspace.showingLauncher, onDismiss: focusTerminal) {
            ConnectionLauncher(workspace: workspace)
        }
        .sheet(item: $editing, onDismiss: focusTerminal) { profile in
            ProfileEditor(profile: profile, isNew: !workspace.profiles.contains { $0.id == profile.id }) {
                profile, password, connect in
                try workspace.save(profile, password: password)
                editing = nil
                if connect { workspace.openSaved(profile) }
            }
        }
        .alert("无法完成操作", isPresented: Binding(
            get: { workspace.error != nil },
            set: { if !$0 { workspace.error = nil } }
        )) {
            Button("好") { workspace.error = nil }
        } message: {
            Text(workspace.error ?? "")
        }
        .confirmationDialog("删除已保存的会话？", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), presenting: removing) { profile in
            Button("删除 \(profile.displayName)", role: .destructive) { workspace.remove(profile) }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            IconButton(icon: "sidebar.left", title: sidebarVisible ? "隐藏连接侧栏" : "显示连接侧栏") {
                sidebarVisible.toggle()
            }
            if !sidebarVisible {
                IconButton(icon: "plus", title: "新建会话", action: newProfile)
                    .keyboardShortcut("n")
            }
            Spacer(minLength: 0)
            Button { workspace.showingLauncher = true } label: {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(WorkspaceTheme.accent)
                    Text("快速连接…")
                        .font(.system(size: 13))
                    Spacer(minLength: 20)
                    ShortcutHint("⌘K")
                }
                .padding(.horizontal, 11)
                .frame(width: 290, height: 32)
                .background(WorkspaceTheme.field, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WorkspaceTheme.divider))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("搜索已保存的会话，或直接输入 SSH 地址")
            Spacer(minLength: 0)
            if !workspace.sessions.isEmpty {
                Label("\(workspace.sessions.count) 个标签", systemImage: "rectangle.on.rectangle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceTheme.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 51)
    }

    private var tabBar: some View {
        HStack(spacing: 5) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(workspace.sessions) { session in
                            SessionTab(session: session, selected: workspace.selectedID == session.id) {
                                if NSApp.currentEvent?.clickCount == 2 {
                                    workspace.clone(session)
                                } else {
                                    workspace.select(session)
                                }
                            } close: {
                                workspace.close(session)
                            }
                            .contextMenu { sessionActions(session) }
                            .id(session.id)
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.vertical, 7)
                }
                .scrollIndicators(.hidden)
                .onChange(of: workspace.selectedID) { id in
                    if let id { scroll.scrollTo(id) }
                }
            }
            IconButton(icon: "plus", title: "打开新连接") { workspace.showingLauncher = true }
                .padding(.trailing, 11)
        }
        .frame(height: 49)
    }

    private var terminals: some View {
        ZStack {
            ForEach(workspace.sessions) { session in
                let selected = workspace.selectedID == session.id
                SessionPane(session: session, selected: selected) {
                    workspace.reconnect(session)
                } menu: {
                    sessionActions(session)
                }
                .opacity(selected ? 1 : 0)
                .allowsHitTesting(selected)
                .accessibilityHidden(!selected)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "terminal")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(WorkspaceTheme.accent)
                .frame(width: 74, height: 74)
                .background(WorkspaceTheme.panel, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(WorkspaceTheme.divider))
                .accessibilityHidden(true)

            VStack(spacing: 7) {
                Text("打开 SSH 会话").font(.system(size: 27, weight: .semibold))
                Text("连接到主机，或从侧栏打开已保存的会话。")
                    .font(.system(size: 13))
                    .foregroundStyle(WorkspaceTheme.secondary)
            }

            HStack(spacing: 10) {
                Button { workspace.showingLauncher = true } label: {
                    Label("快速连接", systemImage: "arrow.up.right")
                }
                .buttonStyle(.borderedProminent)
                Button("新建会话", action: newProfile)
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 11)
                .fill(Color(nsColor: WorkspaceTheme.terminal))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(WorkspaceTheme.divider))
        }
        .padding(12)
    }

    @ViewBuilder
    private func sessionActions(_ session: SSHSession) -> some View {
        if session.disconnected {
            Button("重新连接") { workspace.reconnect(session) }
        } else {
            Button("断开连接") { session.disconnect() }
                .disabled(session.transferring || session.waitingFor != nil)
        }
        Button("在新标签连接") { workspace.connect(session.profile) }
        Button("克隆到相邻标签") { workspace.clone(session) }
        Divider()
        if let profile = workspace.profiles.first(where: { $0.id == session.profile.id }) {
            Button("编辑会话…") { editing = profile }
            Button(profile.isFavorite ? "取消收藏" : "收藏") { workspace.toggleFavorite(profile) }
        } else {
            Button("另存为会话…") { editing = session.profile }
        }
        Button("关闭标签") { workspace.close(session) }
    }

    private func focusTerminal() { workspace.selected?.focusTerminal() }

    private func newProfile() { editing = SessionProfile() }
}

private struct SessionTab: View {
    @ObservedObject var session: SSHSession
    let selected: Bool
    let activate: () -> Void
    let close: () -> Void
    @State private var hovering = false

    private var icon: String {
        if session.transferring || session.waitingFor != nil { return "arrow.up.arrow.down" }
        return session.disconnected ? "circle.dashed" : "terminal"
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: activate) {
                Label(session.profile.displayName, systemImage: icon)
                    .lineLimit(1)
                    .frame(minWidth: 58, maxWidth: 158, alignment: .leading)
                    .padding(.leading, 11)
                    .padding(.trailing, 4)
                    .frame(height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            IconButton(icon: "xmark", title: "关闭 \(session.profile.displayName)", action: close)
        }
        .font(.system(size: 12, weight: selected ? .semibold : .medium))
        .foregroundStyle(selected ? WorkspaceTheme.accent : WorkspaceTheme.secondary)
        .background(selected || hovering ? WorkspaceTheme.panel : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? WorkspaceTheme.divider : .clear))
        .onHover { hovering = $0 }
        .help(session.profile.displayTarget)
    }
}
