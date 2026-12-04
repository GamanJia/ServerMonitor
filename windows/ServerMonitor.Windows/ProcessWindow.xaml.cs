using System.Collections;
using System.ComponentModel;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Threading;
using ServerMonitor.Windows.Core;

namespace ServerMonitor.Windows;

public partial class ProcessWindow : Window
{
    private readonly SshMonitor _monitor;
    private readonly ServerConfig _server;
    private readonly CancellationTokenSource _lifetime = new();
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(10) };
    private ProcessSnapshot? _snapshot;
    private int? _gpuIndex;
    private string _user = string.Empty;
    private string? _error;
    private bool _busy;
    private bool _closed;
    private bool _rendering;

    public ProcessWindow(SshMonitor monitor, ServerConfig server, int? gpuIndex = null)
    {
        _monitor = monitor;
        _server = server;
        _gpuIndex = gpuIndex;
        InitializeComponent();
        Title = TitleText.Text = $"{server.Name} · 进程";
        EndpointText.Text = $"{server.Username}@{server.Host}:{server.Port}";
        Render();
        Loaded += async (_, _) => await RefreshAsync();
        _timer.Tick += async (_, _) => await RefreshAsync();
        Closed += (_, _) =>
        {
            _closed = true;
            _timer.Stop();
            _lifetime.Cancel();
        };
    }

    private ServerProcess? SelectedProcess => (ProcessesGrid.SelectedItem as ProcessRow)?.Process;

    private async Task RefreshAsync()
    {
        if (_busy || _closed)
            return;
        _busy = true;
        RefreshButton.IsEnabled = false;
        RefreshButton.Content = "读取中";
        try
        {
            var snapshot = await _monitor.ProcessesAsync(_server, _lifetime.Token);
            if (!_closed)
            {
                _snapshot = snapshot;
                _error = null;
            }
        }
        catch (OperationCanceledException) when (_closed) { }
        catch (Exception error)
        {
            _error = error.Message;
        }
        finally
        {
            _busy = false;
            if (!_closed)
            {
                RefreshButton.Content = "刷新";
                RefreshButton.IsEnabled = true;
                Render();
            }
        }
    }

    private void Render()
    {
        _rendering = true;
        try
        {
            var previousSelection = SelectedProcess;
            GpuScopeButton.Visibility = _gpuIndex is null ? Visibility.Collapsed : Visibility.Visible;
            GpuScopeButton.Content = _gpuIndex is { } index ? $"GPU #{index}  ×" : string.Empty;
            StatusText.Text = _error is { } error ? $"采集失败：{error}" : string.Empty;
            StatusText.Visibility = _error is null ? Visibility.Collapsed : Visibility.Visible;

            var summary = _snapshot?.Summarize(_gpuIndex).Select(usage => new SummaryRow(usage)).ToArray() ?? [];
            var users = summary.Select(row => row.User)
                .Append(_user)
                .Where(user => user.Length > 0)
                .Distinct(StringComparer.Ordinal)
                .Order(StringComparer.CurrentCultureIgnoreCase)
                .Select(user => new UserChoice(user, user))
                .Prepend(new UserChoice(string.Empty, "所有用户"))
                .ToArray();
            UserPicker.ItemsSource = users;
            UserPicker.SelectedValue = _user;
            SummarySection.Visibility = summary.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            ReplaceRows(SummaryGrid, summary,
                new SortDescription(nameof(SummaryRow.GpuMemoryBytes), ListSortDirection.Descending),
                new SortDescription(nameof(SummaryRow.CpuPercent), ListSortDirection.Descending));
            SummaryGrid.SelectedItem = summary.FirstOrDefault(row => row.User == _user);

            var scoped = _snapshot?.Processes
                .Where(process => _gpuIndex is null || process.Gpus.Any(gpu => gpu.Index == _gpuIndex))
                .ToArray() ?? [];
            var search = SearchBox.Text.Trim();
            var visible = scoped
                .Where(process => _user.Length == 0 || process.User == _user)
                .Where(process => MatchesSearch(process, search))
                .Select(process => new ProcessRow(process, _gpuIndex))
                .ToArray();
            ReplaceRows(ProcessesGrid, visible, new SortDescription(nameof(ProcessRow.CpuPercent), ListSortDirection.Descending));
            ProcessesGrid.SelectedItem = previousSelection is null
                ? null
                : visible.FirstOrDefault(row => IsSameProcess(row.Process, previousSelection));
            RenderDetails(SelectedProcess);
            EmptyPanel.Visibility = visible.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
            ProcessesGrid.Visibility = visible.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            EmptyText.Text = EmptyMessage(scoped.Length);
            FooterText.Text = FooterMessage(visible.Length, scoped.Length);
        }
        finally
        {
            _rendering = false;
        }
    }

    private string EmptyMessage(int scoped)
    {
        if (_snapshot is null)
            return _error is null ? "正在读取进程…" : "暂时无法读取进程。";
        if (_gpuIndex is { } index && scoped == 0)
            return _snapshot.GpuDataAvailable ? $"GPU #{index} 暂无可见计算进程。" : "GPU 进程数据不可用。";
        return scoped > 0 ? "没有匹配的进程。" : "没有可见进程。";
    }

    private string FooterMessage(int visible, int scoped)
    {
        if (_snapshot is not { } snapshot)
            return "CPU 100% 表示占满一个逻辑核心。";
        var count = visible == scoped ? $"{visible} 个进程" : $"显示 {visible} / {scoped} 个进程";
        var truncated = snapshot.IsTruncated ? "   ·   仅显示部分进程" : string.Empty;
        var gpu = !snapshot.GpuDataAvailable ? "NVIDIA 显存数据不可用"
            : _gpuIndex is { } index ? $"统计 GPU #{index} 显存，CPU 和 RSS 为进程整体用量"
            : "显存仅统计 NVIDIA 计算进程";
        return $"{count}{truncated}   ·   {gpu}   ·   CPU 100% = 一个逻辑核心   ·   更新于 {snapshot.CollectedAt.ToLocalTime():HH:mm:ss}";
    }

    private static void ReplaceRows(DataGrid grid, IList rows, params SortDescription[] defaults)
    {
        var existing = grid.Items.SortDescriptions.ToArray();
        var sort = existing.Length == 0 ? defaults : existing;
        var view = new ListCollectionView(rows);
        using (view.DeferRefresh())
        {
            foreach (var description in sort)
                view.SortDescriptions.Add(description);
        }
        grid.ItemsSource = view;
        foreach (var column in grid.Columns)
        {
            column.SortDirection = sort
                .Where(description => description.PropertyName == column.SortMemberPath)
                .Select(description => (ListSortDirection?)description.Direction)
                .FirstOrDefault();
        }
    }

    private static bool MatchesSearch(ServerProcess process, string search) =>
        search.Length == 0 || process.Name.Contains(search, StringComparison.CurrentCultureIgnoreCase) ||
        process.User.Contains(search, StringComparison.CurrentCultureIgnoreCase) ||
        process.TaskName?.Contains(search, StringComparison.CurrentCultureIgnoreCase) == true ||
        process.Pid.ToString(CultureInfo.InvariantCulture).Contains(search, StringComparison.Ordinal);

    private static bool IsSameProcess(ServerProcess left, ServerProcess right) =>
        left.Pid == right.Pid && left.StartTimeTicks == right.StartTimeTicks && left.User == right.User && left.Name == right.Name;

    private void RenderDetails(ServerProcess? process)
    {
        InspectorPanel.Visibility = process is null ? Visibility.Collapsed : Visibility.Visible;
        if (process is null)
            return;

        var task = process.TaskName ?? "—";
        var state = process.StateCode switch
        {
            "R" => "运行中 (R)",
            "S" => "休眠 (S)",
            "D" => "不可中断等待 (D)",
            "T" or "t" => $"已停止 ({process.StateCode})",
            "Z" => "僵尸 (Z)",
            "I" => "空闲 (I)",
            "X" or "x" => $"已退出 ({process.StateCode})",
            { } code => code,
            _ => "—"
        };
        InspectorTitle.Text = $"{process.Name} · PID {process.Pid.ToString(CultureInfo.InvariantCulture)}";
        InspectorInfo.Text = $"任务 {task}   ·   运行时长 {MetricFormat.Duration(process.ElapsedSeconds)}   ·   状态 {state}";
        InspectorGpu.Text = process.Gpus.Count == 0 ? "无 NVIDIA 显存记录"
            : string.Join("   ·   ", process.Gpus.OrderBy(gpu => gpu.Index).Select(FormatGpu));
    }

    private void SetUser(string user)
    {
        if (_user == user || _rendering)
            return;
        _user = user;
        Render();
    }

    private void UserChanged(object sender, SelectionChangedEventArgs args)
    {
        if (IsLoaded && UserPicker.SelectedValue is string user)
            SetUser(user);
    }

    private void SummarySelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (SummaryGrid.SelectedItem is SummaryRow row)
            SetUser(row.User);
    }

    private void SummaryUserClicked(object sender, RoutedEventArgs args)
    {
        if ((sender as FrameworkElement)?.DataContext is SummaryRow row)
            SetUser(row.User);
    }

    private void ProcessSelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (!_rendering && IsLoaded)
            RenderDetails(SelectedProcess);
    }

    private void ProcessNameClicked(object sender, RoutedEventArgs args)
    {
        if ((sender as FrameworkElement)?.DataContext is ProcessRow row)
            ProcessesGrid.SelectedItem = row;
    }

    private void CloseInspectorClicked(object sender, RoutedEventArgs args) => ProcessesGrid.SelectedItem = null;

    private void ClearGpuScopeClicked(object sender, RoutedEventArgs args)
    {
        _gpuIndex = null;
        Render();
    }

    private void SearchChanged(object sender, TextChangedEventArgs args)
    {
        if (IsLoaded)
            Render();
    }

    private void AutoRefreshChanged(object sender, RoutedEventArgs args)
    {
        if (AutoRefresh.IsChecked == true)
            _timer.Start();
        else
            _timer.Stop();
    }

    private async void RefreshClicked(object sender, RoutedEventArgs args) => await RefreshAsync();

    private static string FormatGpu(ProcessGpu gpu) =>
        $"#{gpu.Index} {(gpu.MemoryBytes is { } bytes ? MetricFormat.Bytes(bytes) : "未知")}";

    private sealed record UserChoice(string Username, string Label);

    private sealed class SummaryRow(ProcessUserUsage usage)
    {
        public string User => usage.User;
        public int ProcessCount => usage.ProcessCount;
        public double? CpuPercent => usage.CpuPercent;
        public ulong ResidentMemoryBytes => usage.ResidentMemoryBytes;
        public ulong? GpuMemoryBytes => usage.GpuMemoryBytes;
        public string CpuLabel => $"{(usage.IsCpuIncomplete && CpuPercent is not null ? "≥" : "")}{MetricFormat.Percent(CpuPercent)}";
        public string RssLabel => MetricFormat.Bytes(ResidentMemoryBytes);
        public string GpuLabel => GpuMemoryBytes is { } bytes
            ? $"{(usage.IsGpuMemoryIncomplete ? "≥" : "")}{MetricFormat.Bytes(bytes)}"
            : "—";
    }

    private sealed class ProcessRow(ServerProcess process, int? gpuIndex)
    {
        private readonly ProcessGpu[] _gpus = process.Gpus
            .Where(gpu => gpuIndex is null || gpu.Index == gpuIndex)
            .OrderBy(gpu => gpu.Index)
            .ToArray();

        public ServerProcess Process => process;
        public string Name => process.Name;
        public string User => process.User;
        public int Pid => process.Pid;
        public double? CpuPercent => process.CpuPercent;
        public double MemoryPercent => process.MemoryPercent;
        public ulong ResidentMemoryBytes => process.ResidentMemoryBytes;
        public ulong GpuMemoryBytes => _gpus.Aggregate(0UL, (total, gpu) => UsageMath.AddBytes(total, gpu.MemoryBytes ?? 0));
        public string CpuLabel => MetricFormat.Percent(CpuPercent);
        public string MemoryLabel => MetricFormat.Percent(MemoryPercent);
        public string RssLabel => MetricFormat.Bytes(ResidentMemoryBytes);
        public string GpuLabel => _gpus.Length switch
        {
            0 => "—",
            1 => FormatGpu(_gpus[0]),
            _ when _gpus.All(gpu => gpu.MemoryBytes.HasValue) => $"{_gpus.Length} 张卡 · {MetricFormat.Bytes(GpuMemoryBytes)}",
            _ => $"{_gpus.Length} 张卡"
        };
    }
}
