using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ServerMonitor.Windows.Core;

public static class ServerConfigStore
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        WriteIndented = true,
        Converters = { new JsonStringEnumConverter() },
    };
    private static readonly object ConfigGate = new();
    private static readonly object HostKeyGate = new();
    private static readonly string DataDirectory = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ServerMonitor");
    private static readonly string ConfigPath = Path.Combine(DataDirectory, "servers.json");
    private static readonly string HostKeysPath = Path.Combine(DataDirectory, "ssh-host-keys.json");
    private sealed record SavedServer(ServerConfig Config, string? ProtectedSecret);

    public static IReadOnlyList<ServerConfig> Load()
    {
        lock (ConfigGate)
        {
            if (!File.Exists(ConfigPath))
            {
                return [];
            }
            var saved = JsonSerializer.Deserialize<List<SavedServer>>(File.ReadAllText(ConfigPath), JsonOptions)
                ?? throw new InvalidDataException("服务器配置文件无效");
            return saved.Select(entry => entry.Config with { Secret = Unprotect(entry.ProtectedSecret) }).ToArray();
        }
    }

    public static void Save(IReadOnlyList<ServerConfig> servers)
    {
        lock (ConfigGate)
        {
            var saved = servers.Select(server => new SavedServer(server, Protect(server.Secret))).ToArray();
            WriteJson(ConfigPath, saved);
        }
    }

    // Recognize explicit Host entries. SSH directives that run programs or introduce
    // proxy connections are not evaluated by the monitor.
    public static IReadOnlyList<ServerConfig> ImportSshConfig()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var path = Path.Combine(home, ".ssh", "config");
        if (!File.Exists(path))
        {
            return [];
        }

        var servers = new List<ServerConfig>();
        var seen = new HashSet<(string Host, int Port, string Username)>();
        string[] aliases = [];
        string? hostName = null;
        string? user = null;
        string? identity = null;
        var port = 22;

        void AppendBlock()
        {
            foreach (var alias in aliases)
            {
                if (alias.IndexOfAny(['*', '?', '!']) >= 0)
                {
                    continue;
                }
                var host = hostName ?? alias;
                if (host.ToUpperInvariant() is "GITHUB.COM" or "GITLAB.COM" or "BITBUCKET.ORG")
                {
                    continue;
                }
                var username = user ?? Environment.UserName;
                if (seen.Add((host.ToUpperInvariant(), port, username)))
                {
                    servers.Add(new ServerConfig
                    {
                        Name = alias,
                        Host = host,
                        Port = port,
                        Username = username,
                        IdentityFile = identity is null ? null : ExpandIdentityFile(identity),
                    });
                }
            }
        }

        foreach (var line in File.ReadLines(path))
        {
            var text = line.Split('#', 2)[0].Trim();
            var separator = text.IndexOfAny([' ', '\t', '=']);
            if (separator < 0)
            {
                continue;
            }
            var key = text[..separator].ToLowerInvariant();
            var value = text[(separator + 1)..].TrimStart(' ', '\t', '=').Trim().Trim('"', '\'');
            if (value.Length == 0)
            {
                continue;
            }
            switch (key)
            {
                case "host":
                case "match":
                    AppendBlock();
                    aliases = key == "host" ? value.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries) : [];
                    hostName = null;
                    user = null;
                    identity = null;
                    port = 22;
                    break;
                case "hostname":
                    hostName ??= value;
                    break;
                case "user":
                    user ??= value;
                    break;
                case "port" when int.TryParse(value, out var number) && number is > 0 and <= 65535:
                    port = number;
                    break;
                case "identityfile":
                    identity ??= value;
                    break;
            }
        }
        AppendBlock();
        return servers;
    }

    internal static string ExpandIdentityFile(string path)
    {
        var value = Environment.ExpandEnvironmentVariables(path.Trim());
        return value.StartsWith("~/", StringComparison.Ordinal) || value.StartsWith("~\\", StringComparison.Ordinal)
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), value[2..])
            : value;
    }

    internal static bool TrustHostKey(string host, int port, byte[] publicKey)
    {
        lock (HostKeyGate)
        {
            var pins = File.Exists(HostKeysPath)
                ? JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(HostKeysPath), JsonOptions)
                    ?? throw new InvalidDataException("SSH 主机密钥记录无效")
                : new Dictionary<string, string>();
            var endpoint = $"[{host.ToLowerInvariant()}]:{port}";
            var fingerprint = Convert.ToHexString(SHA256.HashData(publicKey));
            if (pins.TryGetValue(endpoint, out var existing))
            {
                return existing == fingerprint;
            }
            pins.Add(endpoint, fingerprint);
            WriteJson(HostKeysPath, pins);
            return true;
        }
    }

    private static string? Protect(string? secret)
    {
        if (string.IsNullOrEmpty(secret))
        {
            return null;
        }
        var plaintext = Encoding.UTF8.GetBytes(secret);
        try
        {
            return Convert.ToBase64String(ProtectedData.Protect(plaintext, null, DataProtectionScope.CurrentUser));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    private static string? Unprotect(string? secret)
    {
        if (string.IsNullOrEmpty(secret))
        {
            return null;
        }
        var plaintext = ProtectedData.Unprotect(Convert.FromBase64String(secret), null, DataProtectionScope.CurrentUser);
        try
        {
            return Encoding.UTF8.GetString(plaintext);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    private static void WriteJson<T>(string path, T value)
    {
        Directory.CreateDirectory(DataDirectory);
        var tempPath = $"{path}.{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllText(tempPath, JsonSerializer.Serialize(value, JsonOptions));
            File.Move(tempPath, path, overwrite: true);
        }
        finally
        {
            File.Delete(tempPath);
        }
    }
}
