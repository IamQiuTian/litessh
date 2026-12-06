import AppKit
import LiteSSHCore
import SwiftUI

struct ProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var profile: SessionProfile
    @State private var port: String
    @State private var keepAlive: String
    @State private var password = ""
    @State private var problem: String?
    @State private var showAdvanced: Bool
    private let isNew: Bool
    private let save: (SessionProfile, String, Bool) throws -> Void

    init(profile: SessionProfile, isNew: Bool, save: @escaping (SessionProfile, String, Bool) throws -> Void) {
        _profile = State(initialValue: profile)
        _port = State(initialValue: profile.port.map(String.init) ?? "")
        _keepAlive = State(initialValue: String(profile.keepAliveSeconds))
        _showAdvanced = State(initialValue: !profile.extraArguments.isEmpty || profile.keepAliveSeconds != 30)
        self.isNew = isNew
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(isNew ? "新建会话" : "编辑会话", systemImage: "server.rack")
                .font(.system(size: 19, weight: .semibold))
                .padding(18)

            Form {
                Section("连接") {
                    TextField("主机或 SSH Host", text: $profile.host)
                    TextField("用户名", text: $profile.username, prompt: Text("使用 SSH 默认设置"))
                    TextField("端口", text: $port, prompt: Text("使用 SSH 默认设置"))
                    TextField("名称", text: $profile.name, prompt: Text("默认显示连接地址"))
                    TextField("分组", text: $profile.group, prompt: Text("可选"))
                    Toggle("收藏此会话", isOn: $profile.isFavorite)
                }

                Section("身份验证") {
                    LabeledContent("身份文件") {
                        HStack(spacing: 8) {
                            TextField("身份文件", text: $profile.identityFile, prompt: Text("使用 SSH 默认设置"))
                                .labelsHidden()
                            Button("选择…", action: chooseKey)
                        }
                    }
                    Toggle("将密码保存到钥匙串", isOn: $profile.savesPassword)
                    if profile.savesPassword {
                        SecureField("SSH 密码", text: $password, prompt: Text("留空保留原密码"))
                    }
                }

                DisclosureGroup("高级选项", isExpanded: $showAdvanced) {
                    TextField("额外 SSH 参数", text: $profile.extraArguments, prompt: Text("-J bastion"))
                    TextField("保活间隔（秒）", text: $keepAlive, prompt: Text("0 表示关闭"))
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Rectangle().fill(WorkspaceTheme.divider).frame(height: 1)
            if let problem {
                Text(problem)
                    .foregroundStyle(WorkspaceTheme.warning)
                    .font(.callout)
                    .padding([.horizontal, .top], 14)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { submit(connect: false) }
                Button("保存并连接") { submit(connect: true) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 550, height: 495)
        .background(WorkspaceTheme.sidebar)
        .foregroundStyle(WorkspaceTheme.text)
        .tint(WorkspaceTheme.accent)
    }

    private func chooseKey() {
        let chooser = NSOpenPanel()
        chooser.canChooseFiles = true
        chooser.canChooseDirectories = false
        chooser.showsHiddenFiles = true
        chooser.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if chooser.runModal() == .OK, let url = chooser.url {
            profile.identityFile = url.path
        }
    }

    private func submit(connect: Bool) {
        var updated = profile
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.group = updated.group.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.host = updated.host.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.username = updated.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let portText = port.trimmingCharacters(in: .whitespaces)
        if !portText.isEmpty && Int(portText) == nil {
            problem = "请输入有效的端口。"
            return
        }
        updated.port = Int(portText)
        guard let interval = Int(keepAlive.trimmingCharacters(in: .whitespaces)) else {
            problem = "请输入有效的保活间隔。"
            return
        }
        updated.keepAliveSeconds = interval
        if let validationError = updated.validationError() {
            problem = validationError
            return
        }
        do {
            try save(updated, password, connect)
        } catch {
            problem = error.localizedDescription
        }
    }
}
