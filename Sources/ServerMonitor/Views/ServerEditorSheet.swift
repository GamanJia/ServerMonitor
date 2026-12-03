import ServerMonitorCore
import SwiftUI

struct ServerEditorSheet: View {
    enum Mode {
        case add
        case edit(ServerConfig)
    }

    let mode: Mode
    let onSave: (ServerConfig) -> Void
    var onDelete: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var host: String = ""
    @State private var portText: String = "22"
    @State private var username: String = ""
    @State private var authMethod: SSHAuthMethod = .sshKey
    @State private var password: String = ""
    @State private var identityFile: String = ""
    @State private var enabled: Bool = true
    @State private var existingID: String?

    init(mode: Mode, onSave: @escaping (ServerConfig) -> Void, onDelete: (() -> Void)? = nil) {
        self.mode = mode
        self.onSave = onSave
        self.onDelete = onDelete
        if case .edit(let cfg) = mode {
            _existingID = State(initialValue: cfg.id)
            _name = State(initialValue: cfg.name)
            _host = State(initialValue: cfg.host)
            _portText = State(initialValue: String(cfg.port))
            _username = State(initialValue: cfg.username)
            _authMethod = State(initialValue: cfg.authMethod)
            _password = State(initialValue: cfg.password ?? "")
            _identityFile = State(initialValue: cfg.identityFile ?? "")
            _enabled = State(initialValue: cfg.enabled)
        }
    }

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty &&
        !host.trimmingCharacters(in: .whitespaces).isEmpty &&
        !username.trimmingCharacters(in: .whitespaces).isEmpty &&
        (Int(portText) ?? 0) > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existingID == nil ? "添加远程服务器" : "编辑服务器配置")
                .font(.headline)

            Form {
                TextField("显示名称", text: $name, prompt: Text("如: GPU 服务器 01"))
                TextField("主机 IP / 域名", text: $host, prompt: Text("如: 192.168.1.10"))
                TextField("SSH 端口", text: $portText)
                TextField("用户名", text: $username, prompt: Text("如: ubuntu / root"))

                Picker("认证方式", selection: $authMethod) {
                    ForEach(SSHAuthMethod.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                if authMethod == .password {
                    SecureField("SSH 密码", text: $password)
                } else {
                    TextField("私钥路径 (可选)", text: $identityFile, prompt: Text("留空则自动使用 ~/.ssh/config 与默认密钥"))
                }

                Toggle("启用监控", isOn: $enabled)
            }
            .formStyle(.grouped)

            HStack {
                if let onDelete, existingID != nil {
                    Button("删除节点", role: .destructive) {
                        onDelete()
                        dismiss()
                    }
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    let config = ServerConfig(
                        id: existingID ?? UUID().uuidString,
                        name: name.trimmingCharacters(in: .whitespaces),
                        host: host.trimmingCharacters(in: .whitespaces),
                        port: Int(portText) ?? 22,
                        username: username.trimmingCharacters(in: .whitespaces),
                        authMethod: authMethod,
                        password: authMethod == .password ? password : nil,
                        identityFile: authMethod == .sshKey && !identityFile.trimmingCharacters(in: .whitespaces).isEmpty
                            ? identityFile.trimmingCharacters(in: .whitespaces)
                            : nil,
                        enabled: enabled
                    )
                    onSave(config)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!isValid)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}
