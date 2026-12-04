using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using ServerMonitor.Windows.Core;

namespace ServerMonitor.Windows;

public partial class ServerEditorWindow : Window
{
    private readonly ServerConfig? _original;

    public ServerEditorWindow(ServerConfig? original)
    {
        _original = original;
        InitializeComponent();
        if (original is not null)
        {
            Title = Heading.Text = "编辑服务器";
            NameInput.Text = original.Name;
            HostInput.Text = original.Host;
            PortInput.Text = original.Port.ToString(CultureInfo.InvariantCulture);
            UserInput.Text = original.Username;
            AuthenticationPicker.SelectedIndex = original.Authentication == SshAuthentication.Password ? 1 : 0;
            KeyInput.Text = original.IdentityFile ?? string.Empty;
            SecretInput.Password = original.Secret ?? string.Empty;
            EnabledToggle.IsChecked = original.Enabled;
        }
        UpdateAuthentication();
        Loaded += (_, _) => NameInput.Focus();
    }

    public ServerConfig? Result { get; private set; }

    private bool IsPassword => AuthenticationPicker.SelectedIndex == 1;

    private void UpdateAuthentication()
    {
        if (KeyPanel is null || KeyLabel is null || SecretLabel is null)
            return;
        KeyPanel.Visibility = KeyLabel.Visibility = IsPassword ? Visibility.Collapsed : Visibility.Visible;
        SecretLabel.Content = IsPassword ? "SSH 密码" : "私钥口令";
        SecretInput.ToolTip = IsPassword ? "输入 SSH 密码" : "仅在私钥有口令时填写";
    }

    private void AuthenticationChanged(object sender, SelectionChangedEventArgs args)
    {
        if (IsLoaded)
            SecretInput.Clear();
        UpdateAuthentication();
    }

    private void BrowseKeyClicked(object sender, RoutedEventArgs args)
    {
        var picker = new OpenFileDialog { Title = "选择 SSH 私钥文件", CheckFileExists = true };
        if (picker.ShowDialog(this) == true)
            KeyInput.Text = picker.FileName;
    }

    private void SaveClicked(object sender, RoutedEventArgs args)
    {
        var name = NameInput.Text.Trim();
        var host = HostInput.Text.Trim();
        if (host.StartsWith('[') && host.EndsWith(']'))
            host = host[1..^1];
        var username = UserInput.Text.Trim();
        var identityFile = KeyInput.Text.Trim();
        if (name.Length == 0 || host.Length == 0 || username.Length == 0 ||
            host.Any(char.IsWhiteSpace) || host.IndexOfAny(['/', '\\', '@', '[', ']']) >= 0 ||
            username.Any(char.IsWhiteSpace))
        {
            DisplayError("请填写显示名称、有效的主机地址和用户名。");
            return;
        }
        if (!int.TryParse(PortInput.Text.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out var port) || port is < 1 or > 65535)
        {
            DisplayError("SSH 端口必须是 1 到 65535 之间的整数。");
            return;
        }
        if (IsPassword && SecretInput.Password.Length == 0)
        {
            DisplayError("请输入 SSH 密码。");
            return;
        }
        if (!IsPassword && identityFile.Length > 0 && !File.Exists(identityFile))
        {
            DisplayError("请选择存在的私钥文件，或留空以尝试默认 SSH 密钥。");
            return;
        }
        Result = new ServerConfig
        {
            Id = _original?.Id ?? Guid.NewGuid().ToString(),
            Name = name,
            Host = host,
            Port = port,
            Username = username,
            Authentication = IsPassword ? SshAuthentication.Password : SshAuthentication.Key,
            IdentityFile = !IsPassword && identityFile.Length > 0 ? identityFile : null,
            Secret = SecretInput.Password.Length > 0 ? SecretInput.Password : null,
            Enabled = EnabledToggle.IsChecked == true
        };
        DialogResult = true;
    }

    private void DisplayError(string error)
    {
        ErrorText.Text = error;
        ErrorText.Visibility = Visibility.Visible;
    }
}
