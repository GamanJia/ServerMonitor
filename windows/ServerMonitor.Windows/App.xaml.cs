using System.Windows;
using System.Windows.Threading;

namespace ServerMonitor.Windows;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs args)
    {
        base.OnStartup(args);
        var smokeTest = args.Args.Contains("--smoke-test", StringComparer.Ordinal);
        try
        {
            var window = new MainWindow(smokeTest);
            MainWindow = window;
            if (smokeTest)
            {
                window.ContentRendered += (_, _) => Dispatcher.InvokeAsync(() => Shutdown(0), DispatcherPriority.ApplicationIdle);
            }
            window.Show();
        }
        catch (Exception error)
        {
            if (!smokeTest)
            {
                MessageBox.Show($"无法启动 ServerMonitor。\n{error.Message}", "ServerMonitor",
                    MessageBoxButton.OK, MessageBoxImage.Error);
            }
            Shutdown(1);
        }
    }
}
