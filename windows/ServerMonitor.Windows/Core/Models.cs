using System.Text.Json.Serialization;

namespace ServerMonitor.Windows.Core;

public enum SshAuthentication
{
    Key,
    Password,
}

public sealed record ServerConfig
{
    public string Id { get; init; } = Guid.NewGuid().ToString();
    public string Name { get; init; } = "";
    public string Host { get; init; } = "";
    public int Port { get; init; } = 22;
    public string Username { get; init; } = "";
    public SshAuthentication Authentication { get; init; }
    public string? IdentityFile { get; init; }
    public bool Enabled { get; init; } = true;

    [JsonIgnore]
    public string? Secret { get; init; }

    public override string ToString() => Name;
}

public sealed record ServerSnapshot(
    string Hostname,
    double UptimeSeconds,
    double? CpuPercent,
    int Cores,
    double Load1,
    double Load5,
    double Load15,
    ulong MemoryTotalBytes,
    ulong MemoryAvailableBytes,
    ulong SwapTotalBytes,
    ulong SwapFreeBytes,
    IReadOnlyList<Gpu> Gpus,
    IReadOnlyList<Disk> Disks,
    DateTimeOffset CollectedAt,
    int LatencyMs)
{
    public ulong MemoryUsedBytes => MemoryTotalBytes - Math.Min(MemoryTotalBytes, MemoryAvailableBytes);
}

public sealed record Gpu(
    int Index,
    string Uuid,
    string Name,
    double? UtilizationPercent,
    double MemoryUsedMiB,
    double MemoryTotalMiB,
    double? TemperatureC,
    double? PowerDrawW,
    IReadOnlyList<GpuProcess> Processes)
{
    public double MemoryFreeMiB => Math.Max(0, MemoryTotalMiB - MemoryUsedMiB);
    public double MemoryUsedPercent => MemoryTotalMiB > 0
        ? Math.Clamp(100 * MemoryUsedMiB / MemoryTotalMiB, 0, 100)
        : 0;
    public bool IsFree => MemoryUsedPercent < 10 && (UtilizationPercent ?? 0) < 15;
}

public sealed record GpuProcess(int Pid, string User, string Name, double MemoryUsedMiB);

public sealed record Disk(
    string FileSystem,
    string MountPoint,
    ulong TotalBytes,
    ulong UsedBytes,
    ulong AvailableBytes,
    double UsedPercent)
{
    public bool IsSystem => MountPoint == "/boot" ||
        new[] { "/boot/", "/snap/", "/run/", "/sys/", "/proc/" }
            .Any(prefix => MountPoint.StartsWith(prefix, StringComparison.Ordinal));
}

public sealed record ProcessGpu(int Index, ulong? MemoryBytes);

public sealed record ServerProcess(
    int Pid,
    string User,
    string Name,
    double? CpuPercent,
    double MemoryPercent,
    ulong ResidentMemoryBytes,
    IReadOnlyList<ProcessGpu> Gpus,
    string? TaskName,
    double? ElapsedSeconds,
    string? StateCode,
    ulong? StartTimeTicks);

public sealed record ProcessUserUsage(
    string User,
    int ProcessCount,
    double? CpuPercent,
    bool IsCpuIncomplete,
    ulong ResidentMemoryBytes,
    ulong? GpuMemoryBytes,
    bool IsGpuMemoryIncomplete);

public sealed record ProcessSnapshot(
    DateTimeOffset CollectedAt,
    IReadOnlyList<ServerProcess> Processes,
    bool IsTruncated,
    bool GpuDataAvailable)
{
    public IReadOnlyList<ProcessUserUsage> Summarize(int? gpuIndex = null)
    {
        var processes = gpuIndex is int index
            ? Processes.Where(process => process.Gpus.Any(gpu => gpu.Index == index))
            : Processes;
        return processes.GroupBy(process => process.User).Select(group =>
        {
            var cpu = group.Select(process => process.CpuPercent).ToArray();
            var allocations = GpuDataAvailable
                ? group.SelectMany(process => process.Gpus)
                    .Where(gpu => gpuIndex is null || gpu.Index == gpuIndex)
                    .Select(gpu => gpu.MemoryBytes).ToArray()
                : [];
            ulong? gpuBytes = GpuDataAvailable && (allocations.Length == 0 || allocations.Any(bytes => bytes.HasValue))
                ? allocations.Aggregate(0UL, (total, bytes) => UsageMath.AddBytes(total, bytes ?? 0))
                : null;
            return new ProcessUserUsage(
                group.Key,
                cpu.Length,
                cpu.Any(percent => percent.HasValue) ? cpu.Sum(percent => percent ?? 0) : null,
                cpu.Any(percent => !percent.HasValue),
                group.Aggregate(0UL, (total, process) => UsageMath.AddBytes(total, process.ResidentMemoryBytes)),
                gpuBytes,
                allocations.Any(bytes => !bytes.HasValue));
        }).ToArray();
    }
}

internal static class UsageMath
{
    internal static ulong AddBytes(ulong lhs, ulong rhs) => rhs > ulong.MaxValue - lhs
        ? ulong.MaxValue
        : lhs + rhs;
}
