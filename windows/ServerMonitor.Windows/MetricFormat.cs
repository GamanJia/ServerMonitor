namespace ServerMonitor.Windows;

internal static class MetricFormat
{
    private static readonly string[] Units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"];

    public static string Bytes(double value)
    {
        var unit = 0;
        while (value >= 1024 && unit < Units.Length - 1)
        {
            value /= 1024;
            unit++;
        }
        return $"{value:0.#} {Units[unit]}";
    }

    public static string Mebibytes(double value) => Bytes(value * 1_048_576);

    public static string Percent(double? value) => value is { } percent ? $"{percent:0.#}%" : "—";

    public static string Duration(double? seconds)
    {
        if (seconds is not { } value || !double.IsFinite(value) || value < 0 || value >= TimeSpan.MaxValue.TotalSeconds)
            return "—";

        var elapsed = TimeSpan.FromSeconds(value);
        if (elapsed.Days > 0)
            return $"{elapsed.Days} 天 {elapsed.Hours} 小时";
        if (elapsed.Hours > 0)
            return $"{elapsed.Hours} 小时 {elapsed.Minutes} 分";
        if (elapsed.Minutes > 0)
            return $"{elapsed.Minutes} 分 {elapsed.Seconds} 秒";
        return $"{elapsed.Seconds} 秒";
    }
}
