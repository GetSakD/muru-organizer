using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;

namespace FileOrganizer;

/// A file or folder in the tree. What's inside a folder is read when the tree needs it.
public sealed class Node(string path, bool isFolder, string color, string icon)
{
    public string Path { get; } = path;
    public bool IsFolder { get; } = isFolder;
    public string Color { get; } = color;
    public string Icon { get; } = icon;
    public string Name => System.IO.Path.GetFileName(Path);
    public string Where => Ui.PrettyPath(System.IO.Path.GetDirectoryName(Path) ?? "");

    private List<FileSystemInfo>? _inside;
    private List<FileSystemInfo> Inside => _inside ??= IsFolder ? Disk.Visible(Path) : [];
    public int Count => Inside.Count;
    public string CountText => IsFolder ? Count.ToString() : "";

    private List<Node>? _children;
    public List<Node> Children => _children ??= [.. Inside.Take(500).Select(f => Of(f, Color))];

    public static Node Of(FileSystemInfo f, string color) => new(f.FullName, f is DirectoryInfo, color, f is DirectoryInfo ? "folder" : "file");
}

public partial class BrowsePage : UserControl
{
    private CancellationTokenSource _searching = new();

    public BrowsePage()
    {
        InitializeComponent();
        Where.Changed += _ => Reload();
        IsVisibleChanged += (_, _) => { if (IsVisible) Reload(); };
    }

    public void Open(string root)
    {
        Where.Select(root);
        MainWindow.Current.Go("Browse");
    }

    private void Refresh(object sender, RoutedEventArgs e) => Reload();

    private void Reload()
    {
        if (!IsVisible) return;
        Search.Tag = $"Search everything in {Where.Place.Name}";
        Search.Clear();
        Show(null);
        var nodes = Disk.Visible(Where.Place.Path).OfType<DirectoryInfo>().Where(d => FolderLook.IsOurs(d.FullName))
            .Select(d => new Node(d.FullName, true, Theme.ColorOf(d.Name), Taxonomy.Type(d.Name)?.Symbol ?? "folder")).ToList();
        Tree.ItemsSource = nodes;
        NothingText.Text = $"Use Clean Up on {Where.Place.Name} and its folders show up here.";
        Nothing.Visibility = nodes.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private async void Searched(object sender, TextChangedEventArgs e)
    {
        _searching.Cancel();
        var stop = (_searching = new()).Token;
        var words = Search.Text.Trim();
        Results.Visibility = words == "" ? Visibility.Collapsed : Visibility.Visible;
        Tree.Visibility = words == "" ? Visibility.Visible : Visibility.Collapsed;
        if (words == "") { Nothing.Visibility = Tree.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed; return; }
        Nothing.Visibility = Visibility.Collapsed;
        if (words.Length < 2) { Results.ItemsSource = null; return; }
        var root = Where.Place.Path;
        try
        {
            await Task.Delay(200, stop);
            var found = await Task.Run(() => Disk.Inside(root).TakeWhile(_ => !stop.IsCancellationRequested)
                .Where(f => f.Name.Contains(words, StringComparison.CurrentCultureIgnoreCase)).Take(300)
                .Select(f => Node.Of(f, Theme.ColorOf(System.IO.Path.GetRelativePath(root, f.FullName)))).ToList(), stop);
            if (!stop.IsCancellationRequested) Results.ItemsSource = found;
        }
        catch (OperationCanceledException) { }
    }

    private void TreePicked(object sender, RoutedPropertyChangedEventArgs<object> e) => Show(e.NewValue as Node);
    private void ResultPicked(object sender, SelectionChangedEventArgs e) => Show(Results.SelectedItem as Node);

    private async void Show(Node? n)
    {
        Detail.DataContext = n;
        Detail.Visibility = n == null ? Visibility.Collapsed : Visibility.Visible;
        PickSomething.Visibility = n == null ? Visibility.Visible : Visibility.Collapsed;
        PreviewPicture.Source = null;
        PreviewText.Visibility = Visibility.Collapsed;
        if (n == null) return;
        CountLine.Text = n.IsFolder ? $"{n.Count} item{Ui.S(n.Count)} inside" : "";
        CountLine.Visibility = n.IsFolder ? Visibility.Visible : Visibility.Collapsed;
        OpenButton.Content = n.IsFolder ? "Open in File Explorer" : "Open";
        FindButton.Visibility = Preview.Visibility = n.IsFolder ? Visibility.Collapsed : Visibility.Visible;
        if (n.IsFolder) return;
        var (picture, text) = await Task.Run(() => Look(n.Path));
        if (Detail.DataContext != n) return;      // something else was picked in the meantime
        PreviewPicture.Source = picture;
        PreviewText.Text = text;
        PreviewText.Visibility = text == "" ? Visibility.Collapsed : Visibility.Visible;
    }

    private static async Task<(BitmapSource?, string)> Look(string path)
    {
        try
        {
            if (Disk.IsCloudOnly(new FileInfo(path))) return (ShellPicture.Icon(path, 256), "");     // looking inside would download it
            var ext = Rules.Ext(path);
            if (Rules.TextExt.Contains(ext) || Rules.CodeExt.Contains(ext)) return (null, Reader.ReadPlain(path, 20_000));
            var png = Rules.ImageExt.Contains(ext) ? Reader.Thumbnail(path, 1400) : ext == "pdf" ? await Reader.PdfPage(path) : null;
            if (png != null)
            {
                var picture = BitmapFrame.Create(new MemoryStream(png), BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                picture.Freeze();
                return (picture, "");
            }
            return (ShellPicture.Thumbnail(path, 1000) ?? ShellPicture.Icon(path, 256), "");
        }
        catch (Exception) { return (ShellPicture.Icon(path, 256), ""); }       // a damaged file still gets its icon
    }

    private void OpenIt(object sender, RoutedEventArgs e) => Ui.Open(((Node)Detail.DataContext).Path);
    private void FindIt(object sender, RoutedEventArgs e) => Ui.ShowInExplorer(((Node)Detail.DataContext).Path);
}
