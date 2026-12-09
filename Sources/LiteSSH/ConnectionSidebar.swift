import AppKit
import LiteSSHCore
import SwiftUI

struct ConnectionSidebar: View {
    @ObservedObject var workspace: Workspace
    let add: () -> Void
    let edit: (SessionProfile) -> Void
    let remove: (SessionProfile) -> Void
    @State private var filter = ""
    @State private var collapsed: Set<Shelf> = []

    private enum Shelf: Hashable {
        case favorites, ungrouped, group(String), aliases
    }

    var body: some View {
        let profiles = workspace.filteredProfiles(filter)
        let favorites = profiles.filter(\.isFavorite)
        let saved = profiles.filter { !$0.isFavorite }
        let groups = Dictionary(grouping: saved, by: \.group)
        let aliases = workspace.filteredAliases(filter)

        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("连接").font(.system(size: 15, weight: .semibold))
                Spacer()
                IconButton(icon: "plus", title: "新建会话", action: add)
                    .keyboardShortcut("n")
            }
            .padding(.horizontal, 14)
            .frame(height: 51)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(WorkspaceTheme.secondary)
                TextField("搜索名称、主机或分组", text: $filter)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("搜索连接")
                if !filter.isEmpty {
                    Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(WorkspaceTheme.secondary)
                        .accessibilityLabel("清除搜索")
                }
            }
            .font(.system(size: 12))
            .padding(8)
            .background(WorkspaceTheme.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WorkspaceTheme.divider))
            .padding(.horizontal, 12)
            .padding(.bottom, 11)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    if !favorites.isEmpty {
                        shelf(.favorites, title: "收藏", icon: "star", count: favorites.count) {
                            ForEach(favorites, content: savedRow)
                        }
                    }
                    if let ungrouped = groups[""] {
                        shelf(.ungrouped, title: "已保存", icon: "server.rack", count: ungrouped.count) {
                            ForEach(ungrouped, content: savedRow)
                        }
                    }
                    ForEach(groups.keys.filter { !$0.isEmpty }.sorted(), id: \.self) { group in
                        let entries = groups[group, default: []]
                        shelf(.group(group), title: group, icon: "folder", count: entries.count) {
                            ForEach(entries, content: savedRow)
                        }
                    }
                    if !aliases.isEmpty {
                        shelf(.aliases, title: "SSH Config", icon: "network", count: aliases.count) {
                            ForEach(aliases, id: \.self) { alias in
                                CatalogRow(title: alias, detail: "", icon: "network") {
                                    workspace.connect(SessionProfile(host: alias))
                                }
                                .contextMenu {
                                    Button("在新标签连接") {
                                        workspace.connect(SessionProfile(host: alias))
                                    }
                                    Button("另存为会话…") {
                                        edit(SessionProfile(host: alias))
                                    }
                                }
                            }
                        }
                    }
                    if profiles.isEmpty && aliases.isEmpty {
                        Text(filter.isEmpty ? "添加会话，或用快速连接打开主机。" : "没有匹配的连接。")
                            .font(.callout)
                            .foregroundStyle(WorkspaceTheme.secondary)
                            .padding(8)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)

            Rectangle().fill(WorkspaceTheme.divider).frame(height: 1)
            HStack {
                Text("\(workspace.profiles.count) 个已保存会话")
                    .font(.caption)
                    .foregroundStyle(WorkspaceTheme.secondary)
                Spacer()
                IconButton(icon: "arrow.clockwise", title: "重新读取 SSH Config") { workspace.reloadAliases() }
            }
            .padding(.horizontal, 13)
            .frame(height: 38)
        }
        .background(WorkspaceTheme.sidebar)
    }

    private func shelf<Content: View>(
        _ shelf: Shelf, title: String, icon: String, count: Int, @ViewBuilder content: () -> Content
    ) -> some View {
        let expanded = !filter.isEmpty || !collapsed.contains(shelf)
        return VStack(alignment: .leading, spacing: 3) {
            Button {
                if expanded { collapsed.insert(shelf) } else { collapsed.remove(shelf) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .frame(width: 10)
                    Label(title, systemImage: icon).lineLimit(1)
                    Spacer()
                    Text(count, format: .number).monospacedDigit()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(WorkspaceTheme.secondary)
                .padding(.horizontal, 7)
                .frame(height: 23)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!filter.isEmpty)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded { content() }
        }
    }

    private func savedRow(_ profile: SessionProfile) -> some View {
        let active = workspace.selected?.profile.id == profile.id
        return CatalogRow(title: profile.displayName,
                          detail: profile.name.isEmpty ? "" : profile.displayTarget,
                          icon: profile.isFavorite ? "star.fill" : "server.rack",
                          selected: active) {
            if NSApp.currentEvent?.clickCount == 2 {
                workspace.cloneSaved(profile)
            } else {
                workspace.openSaved(profile)
            }
        }
        .help(profile.displayTarget)
        .contextMenu {
            Button("打开") { workspace.openSaved(profile) }
            Button("在新标签连接") { workspace.connect(profile) }
            Button("克隆到相邻标签") { workspace.cloneSaved(profile) }
            Divider()
            Button(profile.isFavorite ? "取消收藏" : "收藏") { workspace.toggleFavorite(profile) }
            Button("编辑会话…") { edit(profile) }
            Button("复制地址") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(profile.displayTarget, forType: .string)
            }
            Divider()
            Button("删除会话…", role: .destructive) { remove(profile) }
        }
    }
}

private struct CatalogRow: View {
    let title: String
    let detail: String
    let icon: String
    var selected = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected || icon == "star.fill" ? WorkspaceTheme.accent : WorkspaceTheme.secondary)
                    .frame(width: 26, height: 26)
                    .background(WorkspaceTheme.field, in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12, weight: .medium))
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(WorkspaceTheme.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if hovering || selected {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(WorkspaceTheme.accent)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 40)
            .background(selected ? WorkspaceTheme.accent.opacity(0.13) : hovering ? WorkspaceTheme.panel : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
