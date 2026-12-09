import AppKit
import Combine
import Darwin
import LiteSSHCore
import SwiftUI

@main
enum LiteSSHMain {
    @MainActor
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        LiteSSHApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct LiteSSHApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var workspace = Workspace()

    var body: some Scene {
        Window("LiteSSH", id: "workspace") {
            WorkspaceView(workspace: workspace)
                .frame(minWidth: 780, minHeight: 500)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1160, height: 720)
        .commands {
            CommandMenu("会话") {
                Button("快速连接…") { workspace.showingLauncher = true }
                    .keyboardShortcut("k")
                Button("在终端中查找…") { workspace.selected?.findInTerminal() }
                    .keyboardShortcut("f")
                    .disabled(workspace.selected == nil)
                Divider()
                Button("重新连接") {
                    if let session = workspace.selected { workspace.reconnect(session) }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(workspace.selected?.disconnected != true)
                Button("关闭当前会话") { workspace.closeSelected() }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                    .disabled(workspace.selected == nil)
                Divider()
                ForEach(1...9, id: \.self) { index in
                    Button("切换到标签 \(index)") { workspace.selectTab(index - 1) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index))))
                        .disabled(workspace.sessions.count < index)
                }
            }
        }
    }
}

final class Workspace: ObservableObject {
    @Published private(set) var profiles: [SessionProfile] = []
    @Published private(set) var aliases: [String] = []
    @Published private(set) var sessions: [SSHSession] = []
    @Published var selectedID: UUID?
    @Published var error: String?
    @Published var showingLauncher = false

    private let store = SessionStore(fileURL: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/LiteSSH/sessions.json"))
    private var storeLoaded = false
    private var sessionObservers: [UUID: AnyCancellable] = [:]

    var selected: SSHSession? { sessions.first { $0.id == selectedID } }

    init() {
        reloadAliases()
        do {
            profiles = try store.load()
            storeLoaded = true
        } catch {
            self.error = "无法读取已保存的会话：\(error.localizedDescription)"
        }
    }

    func reloadAliases() {
        aliases = SSHConfig.loadHosts()
    }

    func filteredProfiles(_ query: String) -> [SessionProfile] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        return profiles.filter { profile in
            let fields = [profile.displayName, profile.displayTarget, profile.group]
            return terms.allSatisfy { term in
                fields.contains { $0.localizedStandardContains(String(term)) }
            }
        }
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    func filteredAliases(_ query: String) -> [String] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        return aliases.filter { alias in
            terms.allSatisfy { alias.localizedStandardContains(String($0)) }
        }
    }

    func openSaved(_ profile: SessionProfile) {
        if let session = sessions.last(where: { $0.profile.id == profile.id && !$0.disconnected }) {
            select(session)
        } else if let session = sessions.last(where: { $0.profile.id == profile.id }) {
            reconnect(session)
        } else {
            connect(profile)
        }
    }

    func select(_ session: SSHSession) {
        selectedID = session.id
        session.terminal.window?.makeFirstResponder(session.terminal)
    }

    func selectTab(_ index: Int) {
        guard sessions.indices.contains(index) else { return }
        select(sessions[index])
    }

    func connect(_ profile: SessionProfile) {
        start(profile)
    }

    func clone(_ session: SSHSession) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        let profile = profiles.first { $0.id == session.profile.id } ?? session.profile
        start(profile, insertingAt: index + 1)
    }

    func cloneSaved(_ profile: SessionProfile) {
        if let index = sessions.lastIndex(where: { $0.profile.id == profile.id }) {
            start(profile, insertingAt: index + 1)
        } else {
            start(profile)
        }
    }

    func reconnect(_ session: SSHSession) {
        guard session.disconnected, let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        let profile = profiles.first { $0.id == session.profile.id } ?? session.profile
        start(profile, replacingAt: index)
    }

    private func start(_ profile: SessionProfile, replacingAt index: Int? = nil, insertingAt insertionIndex: Int? = nil) {
        if let invalid = profile.validationError() {
            error = invalid
            return
        }
        do {
            let args = try SSHCommand.arguments(for: profile)
            let session = SSHSession(profile: profile)
            sessionObservers[session.id] = session.objectWillChange.sink { [weak self] in
                self?.objectWillChange.send()
            }
            if let index {
                sessionObservers[sessions[index].id] = nil
                sessions[index] = session
            } else if let insertionIndex {
                sessions.insert(session, at: min(max(insertionIndex, 0), sessions.count))
            } else {
                sessions.append(session)
            }
            selectedID = session.id
            session.start(arguments: args)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func toggleFavorite(_ profile: SessionProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        var updated = profiles
        updated[index].isFavorite.toggle()
        do {
            try persist(updated)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func closeSelected() {
        if let selected { close(selected) }
    }

    func close(_ session: SSHSession) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        session.close()
        sessionObservers[session.id] = nil
        sessions.remove(at: index)
        if selectedID == session.id {
            selectedID = sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)].id
        }
    }

    func save(_ profile: SessionProfile, password: String) throws {
        let previous = profiles.first { $0.id == profile.id }
        var updated = profiles
        if let index = updated.firstIndex(where: { $0.id == profile.id }) {
            updated[index] = profile
        } else {
            updated.append(profile)
        }
        let account = PasswordStore.account(for: profile)
        let previousAccount = previous.map(PasswordStore.account(for:))
        let writesPassword = profile.savesPassword && !password.isEmpty
        let before = writesPassword ? try PasswordStore.read(account) : nil
        if writesPassword { try PasswordStore.write(password, to: account) }
        do {
            try persist(updated)
        } catch {
            if writesPassword { try? PasswordStore.write(before, to: account) }
            throw error
        }
        if previous?.savesPassword == true, let previousAccount,
           !profile.savesPassword || account != previousAccount {
            try PasswordStore.write(nil, to: previousAccount)
        }
    }

    func remove(_ profile: SessionProfile) {
        do {
            try persist(profiles.filter { $0.id != profile.id })
            if profile.savesPassword {
                try PasswordStore.write(nil, to: PasswordStore.account(for: profile))
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func persist(_ updated: [SessionProfile]) throws {
        guard storeLoaded else {
            throw NSError(domain: "LiteSSH", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "会话文件无法读取，请修复后重新打开 LiteSSH。",
            ])
        }
        try store.save(updated)
        profiles = updated
    }
}
