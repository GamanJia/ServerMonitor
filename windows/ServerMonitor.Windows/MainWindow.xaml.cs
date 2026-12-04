using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using ServerMonitor.Windows.Core;

namespace ServerMonitor.Windows;

public partial class MainWindow : Window
{
    private readonly ObservableCollection<ServerRow> _servers = [];
    private readonly SshMonitor _monitor = new();
    private readonly CancellationTokenSource _lifetime = new();
    private readonly SemaphoreSlim _parallelSamples = new(4);
    private readonly DispatcherTimer _timer = new();
    private bool _closed;

    public MainWindow(bool smokeTest = false)
    {
        InitializeComponent();
        if (!smokeTest)
        {
            foreach (var server in ServerConfigStore.Load())
                _servers.Add(new ServerRow(server));
        }
        ServerList.ItemsSource = _servers;
        ServerList.SelectedIndex = _servers.Count > 0 ? 0 : -1;
        RenderSelected();
        if (!smokeTest)
        {
            Loaded += async (_, _) =>
            {
                UpdateTimer();
                await RefreshAllAsync();
            };
            _timer.Tick += async (_, _) =>
            {
                if (WindowState != WindowState.Minimized)
                    await RefreshAllAsync();
            };
        }
        Closed += (_, _) =>
        {
            _closed = true;
            _timer.Stop();
            _lifetime.Cancel();
            _monitor.Dispose();
        };
    }

    private ServerRow? Selected => ServerList.SelectedItem as ServerRow;

    private async Task RefreshAllAsync() => await Task.WhenAll(_servers.ToArray().Select(RefreshAsync));

    private async Task RefreshAsync(ServerRow row)
    {
        if (!row.Config.Enabled || row.IsBusy || _closed)
            return;

        row.IsBusy = true;
        RenderSelected();
        var cancellation = _lifetime.Token;
        var acquired = false;
        try
        {
            await _parallelSamples.WaitAsync(cancellation);
            acquired = true;
            if (_servers.Contains(row))
            {
                row.Snapshot = await _monitor.SampleAsync(row.Config, cancellation);
                row.Error = null;
            }
        }
        catch (OperationCanceledException) when (_closed) { }
        catch (Exception error)
        {
            row.Error = error.Message;
        }
        finally
        {
            if (acquired)
                _parallelSamples.Release();
            row.IsBusy = false;
            if (!_closed)
                RenderSelected();
        }
    }

    private void UpdateTimer()
    {
        _timer.Stop();
        if (IntervalPicker?.SelectedItem is ComboBoxItem { Tag: string tag } &&
            int.TryParse(tag, out var seconds) && seconds > 0)
        {
            _timer.Interval = TimeSpan.FromSeconds(seconds);
            _timer.Start();
        }
    }

    private void RenderSelected()
    {
        var selected = Selected;
        var enabled = _servers.Count(row => row.Config.Enabled);
        var online = _servers.Where(row => row.Config.Enabled && row.Error is null && row.Snapshot is not null).ToArray();
        var gpuCount = online.Sum(row => row.Snapshot!.Gpus.Count);
        var freeGpus = online.Sum(row => row.Snapshot!.Gpus.Count(gpu => gpu.IsFree));
        OverviewText.Text = _servers.Count == 0
            ? "远程 Linux 服务器监控"
            : $"在线 {online.Length} / {enabled} 台   ·   空闲 GPU {freeGpus} / {gpuCount}";
        FooterText.Text = _servers.Any(row => row.IsBusy) ? "正在采集服务器数据…" : "就绪";
        EmptyPanel.Visibility = selected is null ? Visibility.Visible : Visibility.Collapsed;
        DetailsPanel.Visibility = selected is null ? Visibility.Collapsed : Visibility.Visible;
        EditButton.IsEnabled = ToggleButton.IsEnabled = DeleteButton.IsEnabled = selected is not null;
        RefreshButton.IsEnabled = enabled > 0;
        if (selected is null)
            return;

        ToggleButton.Content = selected.Config.Enabled ? "暂停" : "启用";
        ProcessesButton.IsEnabled = selected.Config.Enabled;
        RefreshServerButton.IsEnabled = selected.Config.Enabled && !selected.IsBusy;
        ServerTitle.Text = selected.Config.Name;
        var sample = selected.Snapshot;
        ServerMeta.Text = sample is null
            ? selected.Endpoint
            : $"{selected.Endpoint}   ·   {sample.Hostname}   ·   运行 {MetricFormat.Duration(sample.UptimeSeconds)}"
              + $"   ·   {sample.LatencyMs} ms   ·   更新于 {sample.CollectedAt.ToLocalTime():HH:mm:ss}";
        var message = !selected.Config.Enabled ? "此服务器已暂停监控。"
            : selected.Error is { } error ? $"采集失败：{error}"
            : sample is null ? (selected.IsBusy ? "正在连接并采集。" : "等待首次采集。") : null;
        StatusPanel.Visibility = message is null ? Visibility.Collapsed : Visibility.Visible;
        ServerStatus.Text = message ?? string.Empty;
        ServerStatus.Foreground = (Brush)FindResource(selected.Error is null ? "MutedBrush" : "ErrorBrush");
        MetricsPanel.Visibility = sample is null ? Visibility.Collapsed : Visibility.Visible;
        if (sample is null)
            return;

        CpuValue.Text = MetricFormat.Percent(sample.CpuPercent);
        CpuBar.Value = Math.Clamp(sample.CpuPercent ?? 0, 0, 100);
        CpuMeta.Text = $"{sample.Cores} 核   ·   负载 {sample.Load1:0.00} / {sample.Load5:0.00} / {sample.Load15:0.00}";
        var memoryUsed = Math.Max(0, (double)sample.MemoryTotalBytes - sample.MemoryAvailableBytes);
        var memoryPercent = sample.MemoryTotalBytes > 0 ? memoryUsed * 100 / sample.MemoryTotalBytes : 0;
        MemoryValue.Text = MetricFormat.Percent(memoryPercent);
        MemoryBar.Value = Math.Clamp(memoryPercent, 0, 100);
        var swap = sample.SwapTotalBytes > 0
            ? $"   ·   Swap {MetricFormat.Bytes(Math.Max(0, (double)sample.SwapTotalBytes - sample.SwapFreeBytes))}"
            : string.Empty;
        MemoryMeta.Text = $"可用 {MetricFormat.Bytes(sample.MemoryAvailableBytes)} / {MetricFormat.Bytes(sample.MemoryTotalBytes)}{swap}";
        var gpus = sample.Gpus.Select(gpu => new GpuRow(gpu)).ToArray();
        GpuTitle.Text = gpus.Length == 0 ? "NVIDIA GPU" : $"NVIDIA GPU   ·   {sample.Gpus.Count(gpu => gpu.IsFree)} / {gpus.Length} 张空闲";
        GpuEmpty.Visibility = gpus.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        GpuGrid.Visibility = gpus.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        GpuGrid.ItemsSource = gpus;
        GpuGrid.IsEnabled = selected.Config.Enabled;
        RenderDisks(sample);
    }

    private void RenderDisks(ServerSnapshot sample)
    {
        var disks = sample.Disks
            .Where(disk => SystemDisksToggle.IsChecked == true || !disk.IsSystem)
            .OrderByDescending(disk => disk.UsedPercent)
            .Select(disk => new DiskRow(disk))
            .ToArray();
        DiskGrid.ItemsSource = disks;
        DiskGrid.Visibility = disks.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        DisksEmpty.Visibility = disks.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private bool Save(IEnumerable<ServerConfig> servers)
    {
        try
        {
            ServerConfigStore.Save(servers.ToArray());
            return true;
        }
        catch (Exception error)
        {
            MessageBox.Show(this, $"无法保存服务器配置。\n{error.Message}", Title, MessageBoxButton.OK, MessageBoxImage.Error);
            return false;
        }
    }

    private async Task AddOrEditAsync(ServerRow? original)
    {
        var editor = new ServerEditorWindow(original?.Config) { Owner = this };
        if (editor.ShowDialog() != true || editor.Result is not { } config)
            return;

        var replacement = new ServerRow(config);
        var next = _servers.Select(row => row == original ? config : row.Config).ToList();
        if (original is null)
            next.Add(config);
        if (!Save(next))
            return;

        if (original is null)
            _servers.Add(replacement);
        else
        {
            _monitor.Forget(original.Config.Id);
            _servers[_servers.IndexOf(original)] = replacement;
        }
        ServerList.SelectedItem = replacement;
        await RefreshAsync(replacement);
    }

    private async void ImportServersClicked(object sender, RoutedEventArgs args)
    {
        try
        {
            var endpoints = _servers.Select(row => EndpointKey(row.Config)).ToHashSet(StringComparer.Ordinal);
            var added = ServerConfigStore.ImportSshConfig()
                .Where(config => endpoints.Add(EndpointKey(config)))
                .Select(config => new ServerRow(config))
                .ToArray();
            if (added.Length == 0)
            {
                MessageBox.Show(this, "SSH 配置中没有新的可导入服务器。", Title);
                return;
            }
            if (!Save(_servers.Concat(added).Select(row => row.Config)))
                return;
            foreach (var row in added)
                _servers.Add(row);
            if (Selected is null)
                ServerList.SelectedItem = added[0];
            await Task.WhenAll(added.Select(RefreshAsync));
        }
        catch (Exception error)
        {
            MessageBox.Show(this, $"无法导入 SSH 配置。\n{error.Message}", Title, MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private static string EndpointKey(ServerConfig config) => $"{config.Username}@{config.Host.ToLowerInvariant()}:{config.Port}";

    private async void ToggleServerClicked(object sender, RoutedEventArgs args)
    {
        if (Selected is not { } selected)
            return;
        var next = selected.Config with { Enabled = !selected.Config.Enabled };
        if (!Save(_servers.Select(row => row == selected ? next : row.Config)))
            return;
        _monitor.Forget(selected.Config.Id);
        var replacement = new ServerRow(next) { Snapshot = selected.Snapshot };
        _servers[_servers.IndexOf(selected)] = replacement;
        ServerList.SelectedItem = replacement;
        await RefreshAsync(replacement);
    }

    private void DeleteServerClicked(object sender, RoutedEventArgs args)
    {
        if (Selected is not { } selected ||
            MessageBox.Show(this, $"删除服务器“{selected.Name}”的本机配置？", Title,
                MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes)
            return;
        if (!Save(_servers.Where(row => row != selected).Select(row => row.Config)))
            return;
        _monitor.Forget(selected.Config.Id);
        var index = _servers.IndexOf(selected);
        _servers.Remove(selected);
        ServerList.SelectedIndex = Math.Min(index, _servers.Count - 1);
        RenderSelected();
    }

    private void OpenProcesses(int? gpuIndex)
    {
        if (Selected is { Config.Enabled: true } selected)
            new ProcessWindow(_monitor, selected.Config, gpuIndex) { Owner = this }.ShowDialog();
    }

    private void SelectedServerChanged(object sender, SelectionChangedEventArgs args)
    {
        if (IsLoaded)
            RenderSelected();
    }

    private void DiskFilterChanged(object sender, RoutedEventArgs args)
    {
        if (IsLoaded && Selected?.Snapshot is { } sample)
            RenderDisks(sample);
    }

    private void IntervalChanged(object sender, SelectionChangedEventArgs args)
    {
        if (IsLoaded)
            UpdateTimer();
    }

    private async void RefreshClicked(object sender, RoutedEventArgs args) => await RefreshAllAsync();
    private async void AddServerClicked(object sender, RoutedEventArgs args) => await AddOrEditAsync(null);
    private async void EditServerClicked(object sender, RoutedEventArgs args)
    {
        if (Selected is { } selected)
            await AddOrEditAsync(selected);
    }
    private async void RefreshServerClicked(object sender, RoutedEventArgs args)
    {
        if (Selected is { } selected)
            await RefreshAsync(selected);
    }
    private void ProcessesClicked(object sender, RoutedEventArgs args) => OpenProcesses(null);
    private void GpuProcessesClicked(object sender, RoutedEventArgs args)
    {
        if ((sender as FrameworkElement)?.DataContext is GpuRow gpu)
            OpenProcesses(gpu.Index);
    }

    private sealed class ServerRow(ServerConfig config) : INotifyPropertyChanged
    {
        public ServerConfig Config { get; } = config;
        public string Name => Config.Name;
        public string Endpoint => $"{Config.Username}@{Config.Host}:{Config.Port}";
        public ServerSnapshot? Snapshot { get; set; }
        public string? Error { get; set; }

        public string Status => !Config.Enabled ? "已暂停" : IsBusy ? "采集中"
            : Error is not null ? "离线" : Snapshot is not null ? "在线" : "待连接";

        private bool _isBusy;
        public bool IsBusy
        {
            get => _isBusy;
            set
            {
                _isBusy = value;
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Status)));
            }
        }

        public event PropertyChangedEventHandler? PropertyChanged;
    }

    private sealed class GpuRow(Gpu gpu)
    {
        public int Index => gpu.Index;
        public string Name => gpu.Name;
        public string Utilization => MetricFormat.Percent(gpu.UtilizationPercent);
        public string Memory => $"{MetricFormat.Mebibytes(gpu.MemoryUsedMiB)} / {MetricFormat.Mebibytes(gpu.MemoryTotalMiB)}";
        public string Temperature => gpu.TemperatureC is { } temp ? $"{temp:0}°C" : "—";
        public string Power => gpu.PowerDrawW is { } watts ? $"{watts:0} W" : "—";
        public int ProcessCount => gpu.Processes.Count;
        public string ProcessesLabel => $"查看 ({ProcessCount})";
    }

    private sealed class DiskRow(Disk disk)
    {
        public string MountPoint => disk.MountPoint;
        public string FileSystem => disk.FileSystem;
        public double UsedPercent => disk.UsedPercent;
        public ulong AvailableBytes => disk.AvailableBytes;
        public ulong TotalBytes => disk.TotalBytes;
        public string Usage => MetricFormat.Percent(UsedPercent);
        public string Free => MetricFormat.Bytes(AvailableBytes);
        public string Total => MetricFormat.Bytes(TotalBytes);
    }
}
