using Microsoft.Win32;
using QRCoder;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace Myself.Desktop;

public partial class MainWindow : Window
{
    private LanServer? server;
    private string? folder;
    private IPAddress address = IPAddress.Loopback;
    private bool closing;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(2) };

    public MainWindow()
    {
        InitializeComponent();
        var first = Networks().First();
        SetAddress(first.Address, first.Name);
        timer.Tick += (_, _) => UpdateCount();
        timer.Start();
    }

    private static IEnumerable<(IPAddress Address, string Name)> Networks()
    {
        foreach (var n in NetworkInterface.GetAllNetworkInterfaces()
            .Where(i => i.OperationalStatus == OperationalStatus.Up)
            .OrderByDescending(i => i.NetworkInterfaceType == NetworkInterfaceType.Wireless80211))
        {
            foreach (var a in n.GetIPProperties().UnicastAddresses)
            {
                if (a.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(a.Address)
                    && LanServer.IsLocal(a.Address))
                    yield return (a.Address, n.Description.Contains("Apple Mobile Device", StringComparison.OrdinalIgnoreCase)
                        ? "iPhone USB" : n.Name);
            }
        }
        yield return (IPAddress.Loopback, "仅本机预览");
    }

    private void SetAddress(IPAddress ip, string name)
    {
        address = ip;
        Network.Text = $"{ip}     ·     {name}";
        Note.Text = IPAddress.IsLoopback(ip) ? "当前仅本机可用。请先连接 Wi-Fi，再切换地址。" : "选好后自动开始共享，关闭窗口即停止。";
    }

    private void ChangeNetwork(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu { PlacementTarget = Switch };
        foreach (var (ip, name) in Networks())
        {
            var item = new MenuItem { Header = $"{ip}    {name}", IsChecked = ip.Equals(address) };
            item.Click += (_, _) => SetAddress(ip, name);
            menu.Items.Add(item);
        }
        menu.IsOpen = true;
    }

    private async void Pick(object sender, RoutedEventArgs e)
    {
        var picker = new OpenFolderDialog { Title = "选择要在手机上刷的视频文件夹", Multiselect = false };
        if (picker.ShowDialog(this) != true) return;
        await Busy(async () =>
        {
            await Stop();
            folder = picker.FolderName;
            Folder.Text = folder;
            Folder.ToolTip = folder;
            Toggle.Visibility = Visibility.Visible;
            Choose.Content = "更换文件夹";
            await Start();
        });
    }

    private async void StartStop(object sender, RoutedEventArgs e) =>
        await Busy(() => server == null ? Start() : Stop());

    private async void Scan(object sender, RoutedEventArgs e) =>
        await Busy(async () => { if (server != null) await server.RefreshAsync(); UpdateCount(); });

    private async Task Busy(Func<Task> action)
    {
        Panel.IsEnabled = false;
        try { await action(); }
        catch (Exception ex)
        {
            await Stop();
            Note.Text = "启动或刷新失败，请检查文件夹、网络与端口。";
            MessageBox.Show(this, ex.Message, "独映", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally { Panel.IsEnabled = true; }
    }

    private async Task Start()
    {
        Status.Text = "●   正在扫描";
        var data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "TiktokOfMyself", "history");
        server = new LanServer(new Library(folder!, data), address);
        await server.StartAsync();
        using var generator = new QRCodeGenerator();
        using var matrix = generator.CreateQrCode(server.PairLink, QRCodeGenerator.ECCLevel.M);
        using var qr = new PngByteQRCode(matrix);
        using var stream = new MemoryStream(qr.GetGraphic(12));
        var image = new BitmapImage();
        image.BeginInit();
        image.CacheOption = BitmapCacheOption.OnLoad;
        image.StreamSource = stream;
        image.EndInit();
        Qr.Source = image;
        Code.Visibility = Refresh.Visibility = Visibility.Visible;
        Empty.Visibility = Visibility.Collapsed;
        Toggle.Content = "停止共享";
        Preview.IsEnabled = Copy.IsEnabled = true;
        Switch.IsEnabled = false;
        Status.Text = IPAddress.IsLoopback(address) ? "●   仅本机" : "●   共享中";
        Note.Text = IPAddress.IsLoopback(address) ? "当前仅本机可用。停止共享后可切换地址。" : "每 30 秒自动扫描。停止后重新开始将生成新二维码。";
        UpdateCount();
    }

    private void UpdateCount()
    {
        if (server?.Library is { LastScan: { } scan } lib)
            Count.Text = lib.ScanError ?? $"{lib.Count:N0} 个视频    ·    {scan:HH:mm:ss} 已扫描";
        else if (server?.Library.ScanError is { } error) Count.Text = error;
    }

    private async Task Stop()
    {
        var previous = server;
        server = null;
        Code.Visibility = Refresh.Visibility = Visibility.Collapsed;
        Empty.Visibility = Visibility.Visible;
        Qr.Source = null;
        Toggle.Content = "开始共享";
        Preview.IsEnabled = Copy.IsEnabled = false;
        Switch.IsEnabled = true;
        Count.Text = "已停止    ·    MP4 / MOV / M4V";
        Status.Text = "●   未共享";
        Note.Text = "可切换地址，再点击开始共享。";
        if (previous != null) await previous.DisposeAsync();
    }

    private void OpenBrowser(object sender, RoutedEventArgs e)
    {
        if (server != null) Process.Start(new ProcessStartInfo(server.PairLink) { UseShellExecute = true });
    }

    private void CopyLink(object sender, RoutedEventArgs e)
    {
        if (server == null) return;
        try { Clipboard.SetText(server.PairLink); Note.Text = "配对链接已复制，请妥善保管。"; }
        catch (System.Runtime.InteropServices.COMException) { Note.Text = "剪贴板正忙，请重试。"; }
    }

    private async void OnClosing(object? sender, CancelEventArgs e)
    {
        if (closing) return;
        e.Cancel = true;
        if (!Panel.IsEnabled) return;
        Panel.IsEnabled = false;
        timer.Stop();
        try { await Stop(); }
        finally { closing = true; _ = Dispatcher.BeginInvoke(Close); }
    }
}
