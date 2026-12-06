import LiteSSHCore
import SwiftUI

struct ConnectionLauncher: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @State private var search = ""
    @State private var selection = 0
    @State private var problem: String?

    private enum Result: Identifiable {
        case saved(SessionProfile)
        case alias(String)
        case address(String)

        var id: String {
            switch self {
            case .saved(let profile): return "profile:\(profile.id)"
            case .alias(let host): return "alias:\(host)"
            case .address: return "address"
            }
        }

        var title: String {
            switch self {
            case .saved(let profile): return profile.displayName
            case .alias(let host): return host
            case .address: return "使用输入的地址连接"
            }
        }

        var detail: String {
            switch self {
            case .saved(let profile): return profile.displayTarget
            case .alias: return "SSH Config"
            case .address(let address): return address
            }
        }

        var icon: String {
            switch self {
            case .saved(let profile): return profile.isFavorite ? "star.fill" : "server.rack"
            case .alias: return "network"
            case .address: return "arrow.up.right"
            }
        }
    }

    private var results: [Result] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = workspace.filteredProfiles(query)
        let profiles = saved.filter(\.isFavorite) + saved.filter { !$0.isFavorite }
        var entries = profiles.map(Result.saved) + workspace.filteredAliases(query).map(Result.alias)
        if !query.isEmpty { entries.append(.address(query)) }
        return entries
    }

    var body: some View {
        let entries = results
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("快速连接").font(.system(size: 17, weight: .semibold))
                Spacer()
                IconButton(icon: "xmark", title: "关闭快速连接") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .top], 17)

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(WorkspaceTheme.accent)
                TextField("搜索会话，或输入 user@host:port", text: $search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { if entries.indices.contains(selection) { open(entries[selection]) } }
                    .accessibilityLabel("快速连接地址")
            }
            .padding(11)
            .background(WorkspaceTheme.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(WorkspaceTheme.divider))
            .padding(17)

            if entries.isEmpty {
                Text("输入主机名、SSH 命令或连接地址。")
                    .foregroundStyle(WorkspaceTheme.secondary)
                    .padding(.horizontal, 20)
                    .frame(height: 78)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(entries.indices, id: \.self) { index in
                                row(entries[index], highlighted: selection == index)
                                    .id(index)
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .frame(height: min(250, CGFloat(entries.count) * 51))
                    .onChange(of: selection) { index in scroll.scrollTo(index) }
                }
            }
            if let problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(WorkspaceTheme.warning)
                    .padding([.horizontal, .top], 17)
            }

            HStack(spacing: 8) {
                ShortcutHint("↑↓")
                Text("选择")
                ShortcutHint("↵")
                Text("打开")
                Spacer()
                ShortcutHint("esc")
                Text("关闭")
            }
            .font(.caption)
            .foregroundStyle(WorkspaceTheme.secondary)
            .padding(17)

            VStack {
                Button("上一条") { moveSelection(-1, count: entries.count) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button("下一条") { moveSelection(1, count: entries.count) }
                    .keyboardShortcut(.downArrow, modifiers: [])
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .frame(width: 530)
        .background(WorkspaceTheme.sidebar)
        .foregroundStyle(WorkspaceTheme.text)
        .onAppear { searchFocused = true }
        .onChange(of: search) { _ in selection = 0; problem = nil }
        .onMoveCommand { direction in
            guard !entries.isEmpty else { return }
            switch direction {
            case .up: selection = max(0, selection - 1)
            case .down: selection = min(entries.count - 1, selection + 1)
            default: break
            }
        }
    }

    private func moveSelection(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selection = min(count - 1, max(0, selection + delta))
    }

    private func row(_ entry: Result, highlighted: Bool) -> some View {
        Button { open(entry) } label: {
            HStack(spacing: 11) {
                Image(systemName: entry.icon)
                    .frame(width: 24)
                    .foregroundStyle(WorkspaceTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.system(size: 13, weight: .medium))
                    Text(entry.detail).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(WorkspaceTheme.secondary)
                }
                .lineLimit(1)
                Spacer()
                if highlighted { Image(systemName: "return").foregroundStyle(WorkspaceTheme.accent) }
            }
            .padding(.horizontal, 10)
            .frame(height: 47)
            .background(highlighted ? WorkspaceTheme.accent.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func open(_ entry: Result) {
        switch entry {
        case .saved(let profile):
            dismiss()
            workspace.openSaved(profile)
        case .alias(let alias):
            dismiss()
            workspace.connect(SessionProfile(host: alias, keepAliveSeconds: 0))
        case .address(let address):
            do {
                let profile = try QuickConnect.parse(address)
                if let invalid = profile.validationError() {
                    problem = invalid
                    return
                }
                dismiss()
                workspace.connect(profile)
            } catch QuickConnect.ParseError.invalidPort {
                problem = "请输入 1–65535 范围内的端口。"
            } catch {
                problem = "无法解析连接地址，请检查主机和 SSH 参数。"
            }
        }
    }
}
