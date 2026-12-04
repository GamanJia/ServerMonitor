using System.Globalization;
using System.IO;
using System.Reflection;

namespace ServerMonitor.Windows.Core;

internal static class LinuxProbe
{
    private const string MetricsBegin = "<<<SM_BEGIN>>>";
    private const string ProcessesBegin = "<<<SM_PROCESS_BEGIN>>>";
    private const string End = "<<<SM_END>>>";
    private static readonly Lazy<string> Script = new(LoadScript);

    internal readonly record struct CpuJiffies(ulong Total, ulong Idle)
    {
        public double? UsageSince(CpuJiffies before)
        {
            if (Total <= before.Total || Idle < before.Idle)
            {
                return null;
            }
            return Math.Clamp(100 * (1 - (double)(Idle - before.Idle) / (Total - before.Total)), 0, 100);
        }
    }

    private enum MetricsSection { Header, Gpus, GpuProcesses, Users, Disks }

    internal static string Command(bool processes, bool initial) =>
        $"printf '%s\\n' {(processes ? "processes" : initial ? "init" : "poll")} | {Script.Value}";

    private static string LoadScript()
    {
        var worker = ReadRawString("SSHWorker.swift", "remoteProbeScript");
        var process = ReadRawString("ProcessProbe.swift", "script");
        // The Swift worker interpolates an escaped function body into its single-quoted sh -c argument.
        const string insertion = """    \#(ProcessProbe.script.replacingOccurrences(of: "'", with: "'\\''"))""";
        if (!worker.Contains(insertion, StringComparison.Ordinal))
        {
            throw new InvalidDataException("内置 SSH 采集脚本无效");
        }
        return worker.Replace(insertion, "    " + process.Replace("'", "'\\''"), StringComparison.Ordinal);
    }

    private static string ReadRawString(string resource, string property)
    {
        using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(resource)
            ?? throw new InvalidDataException("内置 SSH 采集脚本缺失");
        using var reader = new StreamReader(stream);
        var file = reader.ReadToEnd().Replace("\r\n", "\n");
        var prefix = $"static let {property} = #\"\"\"\n";
        var start = file.IndexOf(prefix, StringComparison.Ordinal);
        if (start < 0)
        {
            throw new InvalidDataException("内置 SSH 采集脚本无效");
        }
        start += prefix.Length;
        var end = file.IndexOf("\n\"\"\"#", start, StringComparison.Ordinal);
        return end > start ? file[start..end] : throw new InvalidDataException("内置 SSH 采集脚本无效");
    }

    internal static (ServerSnapshot Snapshot, CpuJiffies? Cpu) ParseMetrics(
        string output, CpuJiffies? previousCpu, DateTimeOffset collectedAt, int latencyMs)
    {
        var host = "";
        var uptime = 0d;
        var cores = 0;
        var load = new double[3];
        CpuJiffies? cpu = null;
        CpuJiffies? initialCpu = null;
        var mem = new Dictionary<string, ulong>();
        var gpus = new Dictionary<int, Gpu>();
        var gpuProcesses = new List<(string Uuid, GpuProcess Process)>();
        var pidUsers = new Dictionary<int, string>();
        var disks = new Dictionary<string, Disk>();
        var section = MetricsSection.Header;

        foreach (var rawLine in Frame(output, MetricsBegin))
        {
            var line = rawLine.Trim();
            switch (line)
            {
                case "": continue;
                case "<<<SM_GPU>>>": section = MetricsSection.Gpus; continue;
                case "<<<SM_GPROC>>>": section = MetricsSection.GpuProcesses; continue;
                case "<<<SM_PUSER>>>": section = MetricsSection.Users; continue;
                case "<<<SM_DISK>>>": section = MetricsSection.Disks; continue;
            }

            switch (section)
            {
                case MetricsSection.Header:
                    var colon = line.IndexOf(':');
                    if (colon < 0)
                    {
                        break;
                    }
                    var key = line[..colon];
                    var value = line[(colon + 1)..].Trim();
                    var fields = Words(value);
                    switch (key)
                    {
                        case "HOST": host = value; break;
                        case "CPUSTAT": cpu = ParseCpu(fields); break;
                        case "CPUSTAT0": initialCpu = ParseCpu(fields); break;
                        case "UPTIME" when fields.Length > 0: uptime = Number(fields[0]) ?? 0; break;
                        case "NPROC": cores = PositiveInt(value) ?? 0; break;
                        case "LOAD":
                            for (var index = 0; index < Math.Min(3, fields.Length); index++)
                            {
                                load[index] = Number(fields[index]) ?? 0;
                            }
                            break;
                        case "MEM" when fields.Length >= 2:
                            if (ByteCount(fields[1], 1024) is ulong bytes)
                            {
                                mem[fields[0]] = bytes;
                            }
                            break;
                    }
                    break;

                case MetricsSection.Gpus:
                    var gpu = line.Split(',', StringSplitOptions.TrimEntries);
                    if (gpu.Length >= 10 && NonnegativeInt(gpu[0]) is int gpuIndex)
                    {
                        gpus[gpuIndex] = new Gpu(gpuIndex, gpu[1], gpu[2], Number(gpu[3]), Number(gpu[5]) ?? 0,
                            Number(gpu[6]) ?? 0, Number(gpu[7]), Number(gpu[8]), []);
                    }
                    break;

                case MetricsSection.GpuProcesses:
                    var info = line.Split(',', 4, StringSplitOptions.TrimEntries);
                    if (info.Length == 4 && PositiveInt(info[1]) is int gpuPid)
                    {
                        gpuProcesses.Add((info[0], new GpuProcess(gpuPid, "?", info[3].Split('/')[^1], Number(info[2]) ?? 0)));
                    }
                    break;

                case MetricsSection.Users:
                    var user = Words(line);
                    if (user.Length >= 2 && PositiveInt(user[0]) is int pid)
                    {
                        pidUsers[pid] = user[1];
                    }
                    break;

                case MetricsSection.Disks:
                    var disk = line.Split('|', 6, StringSplitOptions.TrimEntries);
                    if (disk.Length == 6 && disk[5].Length > 0 && ByteCount(disk[1]) is > 0 and ulong total)
                    {
                        var used = ByteCount(disk[2]) ?? 0;
                        disks.TryAdd(disk[5], new Disk(disk[0], disk[5], total, used, ByteCount(disk[3]) ?? 0,
                            Number(disk[4].TrimEnd('%')) ?? (100d * used / total)));
                    }
                    break;
            }
        }

        if (cpu is null && !mem.ContainsKey("MemTotal") && gpus.Count == 0)
        {
            throw new InvalidDataException("服务器没有返回兼容的 Linux 监控数据");
        }
        var gpuGroups = gpuProcesses.ToLookup(entry => entry.Uuid, entry => entry.Process with
        {
            User = pidUsers.GetValueOrDefault(entry.Process.Pid, "?"),
        });
        var devices = gpus.Values.OrderBy(gpu => gpu.Index).Select(gpu => gpu with
        {
            Processes = gpuGroups[gpu.Uuid].OrderByDescending(process => process.MemoryUsedMiB).ToArray(),
        }).ToArray();
        var memoryTotal = mem.GetValueOrDefault("MemTotal");
        var legacyAvailable = UsageMath.AddBytes(mem.GetValueOrDefault("MemFree"),
            UsageMath.AddBytes(mem.GetValueOrDefault("Buffers"), mem.GetValueOrDefault("Cached")));
        var memoryAvailable = Math.Min(memoryTotal, mem.GetValueOrDefault("MemAvailable", legacyAvailable));
        var baseline = initialCpu ?? previousCpu;
        var snapshot = new ServerSnapshot(host, uptime, baseline is CpuJiffies before ? cpu?.UsageSince(before) : null,
            cores, load[0], load[1], load[2], memoryTotal, memoryAvailable, mem.GetValueOrDefault("SwapTotal"),
            mem.GetValueOrDefault("SwapFree"), devices,
            disks.Values.OrderByDescending(disk => disk.MountPoint == "/")
                .ThenBy(disk => disk.MountPoint, StringComparer.Ordinal).ToArray(),
            collectedAt, latencyMs);
        return (snapshot, cpu);
    }

    internal static ProcessSnapshot ParseProcesses(string output, DateTimeOffset collectedAt)
    {
        var rows = new Dictionary<int, ServerProcess>();
        var gpuIndices = new Dictionary<string, int>();
        var gpuRows = new List<(string Uuid, int Pid, ulong? Bytes)>();
        var memTotal = 0UL;
        var succeeded = false;
        var isTruncated = false;
        var gpuSucceeded = false;
        foreach (var line in Frame(output, ProcessesBegin))
        {
            if (line.StartsWith("PROC:", StringComparison.Ordinal))
            {
                var fields = line[5..].Split('\t');
                if (fields.Length is 5 or 9 && PositiveInt(fields[0]) is int pid &&
                    fields[1].Length > 0 && ByteCount(fields[3], 1024) is ulong rss)
                {
                    var cmd = fields[4].Trim();
                    var task = fields.Length == 9 ? fields[8].Trim() : "";
                    var state = fields.Length == 9 && fields[5].Length == 1 && char.IsAsciiLetter(fields[5][0])
                        ? fields[5] : null;
                    rows.TryAdd(pid, new ServerProcess(pid, fields[1], cmd.Length > 0 ? cmd : "未知",
                        Number(fields[2]), 0, rss, [],
                        task.Length is > 0 and <= 128 && !task.Contains('/') && !task.Any(char.IsControl) ? task : null,
                        fields.Length == 9 ? Number(fields[6]) : null, state,
                        fields.Length == 9 ? ByteCount(fields[7]) : null));
                }
            }
            else if (line.StartsWith("MEMTOTAL:", StringComparison.Ordinal))
            {
                memTotal = ByteCount(line[9..], 1024) ?? 0;
            }
            else if (line.StartsWith("GPU:", StringComparison.Ordinal))
            {
                var fields = line[4..].Split(',', StringSplitOptions.TrimEntries);
                if (fields.Length == 2 && NonnegativeInt(fields[0]) is int index && fields[1].Length > 0)
                {
                    gpuIndices[fields[1]] = index;
                }
            }
            else if (line.StartsWith("VRAM:", StringComparison.Ordinal))
            {
                var fields = line[5..].Split(',', StringSplitOptions.TrimEntries);
                if (fields.Length == 3 && PositiveInt(fields[1]) is int pid)
                {
                    gpuRows.Add((fields[0], pid, ByteCount(fields[2], 1_048_576)));
                }
            }
            else
            {
                switch (line)
                {
                    case "RESULT:ok": succeeded = true; break;
                    case "TRUNCATED:1": isTruncated = true; break;
                    case "GPUOK": gpuSucceeded = true; break;
                }
            }
        }
        if (!succeeded || rows.Count == 0 || memTotal == 0)
        {
            throw new InvalidDataException("服务器没有返回兼容的 Linux 进程数据");
        }
        var gpuAvailable = gpuSucceeded && gpuIndices.Count > 0;
        var gpuByPid = new Dictionary<int, Dictionary<int, ulong?>>();
        if (gpuAvailable)
        {
            foreach (var gpu in gpuRows)
            {
                if (!rows.ContainsKey(gpu.Pid) || !gpuIndices.TryGetValue(gpu.Uuid, out var index))
                {
                    continue;
                }
                if (!gpuByPid.TryGetValue(gpu.Pid, out var devices))
                {
                    devices = [];
                    gpuByPid.Add(gpu.Pid, devices);
                }
                if (!devices.TryGetValue(index, out var previous) ||
                    gpu.Bytes is ulong bytes && (!previous.HasValue || bytes > previous))
                {
                    devices[index] = gpu.Bytes;
                }
            }
        }
        var processes = rows.Values.Select(process => process with
        {
            MemoryPercent = 100d * process.ResidentMemoryBytes / memTotal,
            Gpus = gpuByPid.TryGetValue(process.Pid, out var devices)
                ? devices.OrderBy(entry => entry.Key).Select(entry => new ProcessGpu(entry.Key, entry.Value)).ToArray()
                : [],
        }).ToArray();
        return new ProcessSnapshot(collectedAt, processes, isTruncated, gpuAvailable);
    }

    private static IReadOnlyList<string> Frame(string output, string begin)
    {
        var lines = output.Split('\n').Select(line => line.TrimEnd('\r')).ToArray();
        var start = Array.IndexOf(lines, begin);
        var end = start >= 0 ? Array.IndexOf(lines, End, start + 1) : -1;
        if (end <= start)
        {
            throw new InvalidDataException("SSH 采集响应不完整");
        }
        return lines[(start + 1)..end];
    }

    private static CpuJiffies? ParseCpu(string[] fields)
    {
        if (fields.Length < 5 || fields[0] != "cpu")
        {
            return null;
        }
        var total = 0UL;
        var idle = 0UL;
        for (var index = 1; index <= Math.Min(8, fields.Length - 1); index++)
        {
            if (ByteCount(fields[index]) is not ulong value)
            {
                return null;
            }
            total = UsageMath.AddBytes(total, value);
            if (index is 4 or 5)
            {
                idle = UsageMath.AddBytes(idle, value);
            }
        }
        return new CpuJiffies(total, idle);
    }

    private static string[] Words(string value) => value.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
    private static int? NonnegativeInt(string value) =>
        int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out var number) && number >= 0 ? number : null;
    private static int? PositiveInt(string value) => NonnegativeInt(value) is > 0 and int number ? number : null;
    private static double? Number(string value) =>
        double.TryParse(value, NumberStyles.Float, CultureInfo.InvariantCulture, out var number) &&
            double.IsFinite(number) && number >= 0 ? number : null;
    private static ulong? ByteCount(string value, ulong unit = 1) =>
        ulong.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out var number) &&
            number <= ulong.MaxValue / unit ? number * unit : null;
}
