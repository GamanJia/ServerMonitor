using System.Diagnostics;
using System.IO;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Renci.SshNet;
using Renci.SshNet.Common;

namespace ServerMonitor.Windows.Core;

public sealed class SshMonitor : IDisposable
{
    private readonly Dictionary<string, Session> sessions = [];
    private bool disposed;

    public Task<ServerSnapshot> SampleAsync(ServerConfig server, CancellationToken ct = default) =>
        GetSession(server.Id).SampleAsync(server, ct);

    public Task<ProcessSnapshot> ProcessesAsync(ServerConfig server, CancellationToken ct = default) =>
        GetSession(server.Id).ProcessesAsync(server, ct);

    public void Forget(string serverId)
    {
        Session? removed;
        lock (sessions)
        {
            sessions.Remove(serverId, out removed);
        }
        removed?.Close();
    }

    public void Dispose()
    {
        Session[] active;
        lock (sessions)
        {
            if (disposed)
            {
                return;
            }
            disposed = true;
            active = sessions.Values.ToArray();
            sessions.Clear();
        }
        foreach (var session in active)
        {
            session.Close();
        }
    }

    private Session GetSession(string id)
    {
        lock (sessions)
        {
            ObjectDisposedException.ThrowIf(disposed, this);
            if (!sessions.TryGetValue(id, out var session))
            {
                session = new Session();
                sessions.Add(id, session);
            }
            return session;
        }
    }

    private sealed class Session
    {
        private readonly CancellationTokenSource lifetime = new();
        private readonly SemaphoreSlim gate = new(1, 1);
        private Connection? connection;
        private LinuxProbe.CpuJiffies? previousCpu;

        public Task<ServerSnapshot> SampleAsync(ServerConfig server, CancellationToken ct) =>
            RunAsync(server, async (client, ct) =>
            {
                var watch = Stopwatch.StartNew();
                var frame = await client.ReadAsync(processes: false, initial: previousCpu is null, ct).ConfigureAwait(false);
                var (snapshot, cpu) = LinuxProbe.ParseMetrics(frame, previousCpu, DateTimeOffset.Now, (int)watch.ElapsedMilliseconds);
                previousCpu = cpu;
                return snapshot;
            }, ct);

        public Task<ProcessSnapshot> ProcessesAsync(ServerConfig server, CancellationToken ct) =>
            RunAsync(server, async (client, ct) =>
            {
                var frame = await client.ReadAsync(processes: true, initial: false, ct).ConfigureAwait(false);
                return LinuxProbe.ParseProcesses(frame, DateTimeOffset.Now);
            }, ct);

        public void Close()
        {
            lifetime.Cancel();
            _ = Task.Run(async () =>
            {
                await gate.WaitAsync().ConfigureAwait(false);
                try
                {
                    Reset();
                }
                finally
                {
                    gate.Release();
                }
            });
        }

        private Task<T> RunAsync<T>(ServerConfig server, Func<Connection, CancellationToken, Task<T>> sample,
            CancellationToken ct) => Task.Run(async () =>
        {
            using var request = CancellationTokenSource.CreateLinkedTokenSource(ct, lifetime.Token);
            await gate.WaitAsync(request.Token).ConfigureAwait(false);
            try
            {
                if (!server.Enabled)
                {
                    throw new InvalidOperationException("此服务器已暂停");
                }
                if (connection is null || !connection.Matches(server))
                {
                    Reset();
                    connection = await Connection.OpenAsync(server, request.Token).ConfigureAwait(false);
                }
                return await sample(connection, request.Token).ConfigureAwait(false);
            }
            catch
            {
                Reset();
                throw;
            }
            finally
            {
                gate.Release();
            }
        }, ct);

        private void Reset()
        {
            connection?.Dispose();
            connection = null;
            previousCpu = null;
        }
    }

    private sealed class Connection(ServerConfig server, SshClient client, PrivateKeyFile[] keys) : IDisposable
    {
        public bool Matches(ServerConfig candidate) => client.IsConnected &&
            server.Host == candidate.Host && server.Port == candidate.Port && server.Username == candidate.Username &&
            server.Authentication == candidate.Authentication && server.IdentityFile == candidate.IdentityFile &&
            server.Secret == candidate.Secret;

        public static async Task<Connection> OpenAsync(ServerConfig server, CancellationToken cancellation)
        {
            var host = server.Host.Trim().Trim('[', ']');
            var username = server.Username.Trim();
            if (string.IsNullOrWhiteSpace(host) || string.IsNullOrWhiteSpace(username) || server.Port is < 1 or > 65535)
            {
                throw new ArgumentException("请填写有效的主机、端口和 SSH 用户名");
            }
            if (server.Authentication == SshAuthentication.Password && string.IsNullOrEmpty(server.Secret))
            {
                throw new ArgumentException("请填写 SSH 密码");
            }

            var keys = server.Authentication == SshAuthentication.Key ? ReadKeys(server) : [];
            SshClient? client = null;
            string? keyFailure = null;
            try
            {
                client = server.Authentication == SshAuthentication.Password
                    ? new SshClient(host, server.Port, username, server.Secret!)
                    : new SshClient(host, server.Port, username, keys);
                client.ConnectionInfo.Timeout = TimeSpan.FromSeconds(8);
                client.KeepAliveInterval = TimeSpan.FromSeconds(20);
                client.HostKeyReceived += (_, args) =>
                {
                    args.CanTrust = false;
                    try
                    {
                        args.CanTrust = ServerConfigStore.TrustHostKey(host, server.Port, args.HostKey);
                        if (!args.CanTrust)
                        {
                            keyFailure = "SSH 主机密钥改变，已拒绝连接。请联系管理员核对服务器指纹";
                        }
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
                    {
                        keyFailure = "无法读取或保存 SSH 主机密钥记录，已拒绝连接";
                    }
                };
                await client.ConnectAsync(cancellation).ConfigureAwait(false);
                return new Connection(server, client, keys);
            }
            catch (Exception ex)
            {
                client?.Dispose();
                foreach (var key in keys)
                {
                    key.Dispose();
                }
                cancellation.ThrowIfCancellationRequested();
                if (keyFailure is not null)
                {
                    throw new InvalidOperationException(keyFailure);
                }
                switch (ex)
                {
                    case SshAuthenticationException:
                        throw new InvalidOperationException("SSH 认证失败。请检查用户名、密码或私钥");
                    case SshOperationTimeoutException:
                        throw new TimeoutException("SSH 连接超时");
                    case SshException or SocketException or IOException:
                        throw new InvalidOperationException("SSH 连接失败。请检查主机、端口和网络");
                    default:
                        throw;
                }
            }
        }

        public async Task<string> ReadAsync(bool processes, bool initial, CancellationToken cancellation)
        {
            using var request = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
            request.CancelAfter(TimeSpan.FromSeconds(12));
            using var command = client.CreateCommand(LinuxProbe.Command(processes, initial));
            command.CommandTimeout = TimeSpan.FromSeconds(12);
            Task<string>? output = null;
            Task<string>? errors = null;
            Task? result = null;
            try
            {
                var execution = command.ExecuteAsync(request.Token);
                output = ReadOutputAsync(command.OutputStream, processes ? 4_000_000 : 512_000, request);
                errors = ReadOutputAsync(command.ExtendedOutputStream, 64_000, request);
                result = Task.WhenAll(execution, output, errors);
                await result.WaitAsync(request.Token).ConfigureAwait(false);
                if (command.ExitStatus is not 0)
                {
                    throw new InvalidOperationException("远程 Linux 采集命令运行失败");
                }
                return await output.ConfigureAwait(false);
            }
            catch (Exception ex) when (ex is SshException or OperationCanceledException)
            {
                cancellation.ThrowIfCancellationRequested();
                if (output?.Exception?.InnerException is InvalidDataException ||
                    errors?.Exception?.InnerException is InvalidDataException)
                {
                    throw new InvalidDataException("SSH 采集响应超出限制");
                }
                if (ex is OperationCanceledException or SshOperationTimeoutException)
                {
                    throw new TimeoutException("SSH 采集超时");
                }
                throw new InvalidOperationException("SSH 采集连接中断");
            }
            finally
            {
                // A timed-out read can still be unblocking in SSH.NET as the command is disposed.
                if (result is not null)
                {
                    _ = result.ContinueWith(task => _ = task.Exception, TaskContinuationOptions.OnlyOnFaulted);
                }
            }
        }

        public void Dispose()
        {
            client.Dispose();
            foreach (var key in keys)
            {
                key.Dispose();
            }
        }

        private static async Task<string> ReadOutputAsync(Stream stream, int capacity, CancellationTokenSource request)
        {
            using var output = new MemoryStream();
            var buffer = new byte[8192];
            while (await stream.ReadAsync(buffer, request.Token).ConfigureAwait(false) is > 0 and int count)
            {
                if (output.Length + count > capacity)
                {
                    request.Cancel();
                    throw new InvalidDataException("SSH 采集响应超出限制");
                }
                output.Write(buffer, 0, count);
            }
            return Encoding.UTF8.GetString(output.GetBuffer(), 0, (int)output.Length);
        }

        private static PrivateKeyFile[] ReadKeys(ServerConfig server)
        {
            var selected = !string.IsNullOrWhiteSpace(server.IdentityFile);
            var keyPaths = selected
                ? new[] { ServerConfigStore.ExpandIdentityFile(server.IdentityFile!) }
                : new[] { "id_ed25519", "id_ecdsa", "id_rsa" }.Select(name =>
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".ssh", name));
            var keys = new List<PrivateKeyFile>();
            foreach (var path in keyPaths)
            {
                if (!File.Exists(path))
                {
                    continue;
                }
                try
                {
                    keys.Add(string.IsNullOrEmpty(server.Secret)
                        ? new PrivateKeyFile(path)
                        : new PrivateKeyFile(path, server.Secret));
                }
                catch (Exception ex) when (ex is IOException or SshException or ArgumentException or
                    UnauthorizedAccessException or CryptographicException)
                {
                    // Passwordless defaults can include unavailable or encrypted keys.
                    // Continue to usable files and report a single actionable error if none load.
                }
            }
            return keys.Count > 0
                ? keys.ToArray()
                : throw new InvalidOperationException("未找到可用的 SSH 私钥。请选择正确的文件并检查私钥口令");
        }
    }
}
