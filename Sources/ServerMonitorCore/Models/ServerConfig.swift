import Foundation

public enum SSHAuthMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case sshKey = "sshKey"
    case password = "password"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sshKey: return "SSH 密钥 / 免密"
        case .password: return "密码认证"
        }
    }
}

public struct ServerConfig: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    public var authMethod: SSHAuthMethod
    public var password: String?
    public var identityFile: String?
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        host: String,
        port: Int = 22,
        username: String = "ubuntu",
        authMethod: SSHAuthMethod = .sshKey,
        password: String? = nil,
        identityFile: String? = nil,
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.password = password
        self.identityFile = identityFile
        self.enabled = enabled
    }

    public var sshCommandHint: String {
        if port == 22 {
            return "ssh \(username)@\(host)"
        }
        return "ssh -p \(port) \(username)@\(host)"
    }
}

public enum ServerConfigStore {
    public static var customConfigURL: URL?

    public static var defaultConfigURL: URL {
        if let custom = customConfigURL {
            return custom
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("ServerMonitor", isDirectory: true)
            .appendingPathComponent("servers.json")
    }

    public static func load() -> [ServerConfig] {
        let url = defaultConfigURL
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([ServerConfig].self, from: data),
           !decoded.isEmpty {
            return decoded
        }
        // Fallback: check local directory config/servers.json if present
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("config/servers.json")
        if let data = try? Data(contentsOf: cwdURL),
           let decoded = try? JSONDecoder().decode([ServerConfig].self, from: data),
           !decoded.isEmpty {
            return decoded
        }
        return []
    }

    public static func save(_ servers: [ServerConfig]) throws {
        let url = defaultConfigURL
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
                .posixPermissions: 0o700
            ])
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(servers)
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Parses non-wildcard entries from ~/.ssh/config for quick one-click onboarding.
    public static func parseSSHConfig(content: String) -> [ServerConfig] {
        struct RawEntry {
            var aliases: [String]
            var hostName: String?
            var user: String?
            var port: Int = 22
            var identityFile: String?
        }

        var entries: [RawEntry] = []
        var current: RawEntry?

        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            // Strip inline comments
            let uncommented = trimmed.split(separator: "#", maxSplits: 1).first.map(String.init) ?? trimmed
            let parts = uncommented.split(maxSplits: 1, whereSeparator: { $0.isWhitespace || $0 == "=" })
            guard parts.count == 2 else { continue }

            let key = parts[0].lowercased()
            let val = parts[1].trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"'")))

            if key == "host" {
                if let cur = current {
                    entries.append(cur)
                }
                let aliases = val.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                current = RawEntry(aliases: aliases)
            } else if current != nil {
                switch key {
                case "hostname":
                    current?.hostName = val
                case "user":
                    current?.user = val
                case "port":
                    if let p = Int(val), p > 0 { current?.port = p }
                case "identityfile":
                    if current?.identityFile == nil {
                        current?.identityFile = val
                    }
                default:
                    break
                }
            }
        }
        if let cur = current {
            entries.append(cur)
        }

        var result: [ServerConfig] = []
        var seen = Set<String>()
        for entry in entries {
            for alias in entry.aliases {
                if alias.contains("*") || alias.contains("?") || alias.hasPrefix("!") {
                    continue
                }
                let host = entry.hostName ?? alias
                if host == "github.com" || host == "gitlab.com" || host == "bitbucket.org" {
                    continue
                }
                let user = entry.user ?? NSUserName()
                let dedupeKey = "\(user)@\(host):\(entry.port)"
                guard !seen.contains(dedupeKey) else { continue }
                seen.insert(dedupeKey)

                result.append(ServerConfig(
                    name: alias,
                    host: host,
                    port: entry.port,
                    username: user,
                    authMethod: .sshKey,
                    identityFile: entry.identityFile,
                    enabled: true
                ))
            }
        }
        return result
    }

    public static func loadFromUserSSHConfig() -> [ServerConfig] {
        let path = NSString(string: "~/.ssh/config").expandingTildeInPath
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return []
        }
        return parseSSHConfig(content: content)
    }
}
