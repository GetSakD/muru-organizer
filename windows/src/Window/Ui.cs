using System.Collections.Concurrent;
using System.Diagnostics;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Documents;
using System.Windows.Media;

namespace FileOrganizer;

/// Draws one of the icons in SymbolPaths, in the text color around it.
public sealed class Symbol : FrameworkElement
{
    public static readonly DependencyProperty IconProperty = DependencyProperty.Register(nameof(Icon), typeof(string), typeof(Symbol),
        new FrameworkPropertyMetadata("", FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty ForegroundProperty = TextElement.ForegroundProperty.AddOwner(typeof(Symbol),
        new FrameworkPropertyMetadata(Brushes.Black, FrameworkPropertyMetadataOptions.AffectsRender | FrameworkPropertyMetadataOptions.Inherits));
    private static readonly Dictionary<string, Geometry> Parsed = [];

    public string Icon { get => (string)GetValue(IconProperty); set => SetValue(IconProperty, value); }
    public Brush Foreground { get => (Brush)GetValue(ForegroundProperty); set => SetValue(ForegroundProperty, value); }

    protected override void OnRender(DrawingContext dc)
    {
        if (!SymbolPaths.All.TryGetValue(Icon, out var path)) return;
        if (!Parsed.TryGetValue(Icon, out var shape)) { Parsed[Icon] = shape = Geometry.Parse(path); shape.Freeze(); }
        dc.PushTransform(new ScaleTransform(ActualWidth / 256, ActualHeight / 256));
        dc.DrawGeometry(Foreground, null, shape);
        dc.Pop();
    }
}

/// Shows the icon File Explorer uses for a file: Ui:FileIcon.Path="..." on an Image.
public static class FileIcon
{
    public static readonly DependencyProperty PathProperty = DependencyProperty.RegisterAttached("Path", typeof(string), typeof(FileIcon), new(null, OnPath));
    public static string? GetPath(DependencyObject o) => (string?)o.GetValue(PathProperty);
    public static void SetPath(DependencyObject o, string? value) => o.SetValue(PathProperty, value);
    private static readonly ConcurrentDictionary<string, ImageSource?> Known = new();

    private static async void OnPath(DependencyObject o, DependencyPropertyChangedEventArgs e)
    {
        var image = (Image)o;
        image.Source = null;
        if (e.NewValue is not string path) return;
        var ext = Rules.Ext(path);
        // programs and folders can each have their own icon, everything else shares one per type
        var key = ext is "" or "exe" or "ico" or "msi" ? path : ext;
        var icon = await Task.Run(() => Known.GetOrAdd(key, _ => ShellPicture.Icon(path, 64)));
        if (GetPath(image) == path) image.Source = icon;
    }
}

/// Small helpers for the pages.
public static class Ui
{
    private sealed class To(Func<object?, object?, object> f) : IValueConverter
    {
        public object Convert(object? value, Type type, object? parameter, CultureInfo culture) => f(value, parameter);
        public object ConvertBack(object? value, Type type, object? parameter, CultureInfo culture) => throw new NotSupportedException();
    }

    private static Visibility Show(bool yes) => yes ? Visibility.Visible : Visibility.Collapsed;

    public static readonly IValueConverter Shown = new To((v, _) => Show(v is true));
    public static readonly IValueConverter Hidden = new To((v, _) => Show(v is not true));
    public static readonly IValueConverter HasText = new To((v, _) => Show(v is string { Length: > 0 }));
    public static readonly IValueConverter IsEmptyText = new To((v, _) => Show(v is null or ""));
    public static readonly IValueConverter HasValue = new To((v, _) => Show(v != null));
    public static readonly IValueConverter Equal = new To((v, p) => Show(v?.ToString() == p?.ToString()));

    /// "C:\Users\x\Desktop\PDFs\Money" -> "Desktop › PDFs › Money"
    public static string PrettyPath(string path) =>
        string.Join(" › ", (Disk.Contains(KnownFolders.Home, path) ? path[KnownFolders.Home.Length..] : path).Split('\\', StringSplitOptions.RemoveEmptyEntries));

    public static string S(int n) => n == 1 ? "" : "s";

    public static void Open(string path) => Run(path, "");
    public static void ShowInExplorer(string path) => Run("explorer.exe", $"/select,\"{path}\"");

    private static void Run(string file, string args)
    {
        try { Process.Start(new ProcessStartInfo(file, args) { UseShellExecute = true })?.Dispose(); }
        catch (System.ComponentModel.Win32Exception e) { MessageBox.Show(e.Message, "File Organizer"); }   // no app opens this type, or it's gone
    }

    /// Sets a brush that follows light and dark mode.
    public static void Color(FrameworkElement e, DependencyProperty property, string name) => e.SetResourceReference(property, name);

    public static readonly DependencyProperty ColorNameProperty = DependencyProperty.RegisterAttached("ColorName", typeof(string), typeof(Ui),
        new(null, (o, e) => { if (e.NewValue is string name) Color((FrameworkElement)o, TextElement.ForegroundProperty, name); }));
    public static string? GetColorName(DependencyObject o) => (string?)o.GetValue(ColorNameProperty);
    public static void SetColorName(DependencyObject o, string? value) => o.SetValue(ColorNameProperty, value);
}

/// A folder the person can pick at the top of Clean Up and Browse.
public sealed record Place(string Name, string Path)
{
    public static readonly Place[] Standard =
    [
        .. new Place[]
        {
            new("Desktop", KnownFolders.Desktop), new("Downloads", KnownFolders.Downloads), new("Documents", KnownFolders.Documents),
            new("Pictures", KnownFolders.Pictures), new("Videos", KnownFolders.Videos),
        }.Where(p => p.Path != ""),
    ];
    public override string ToString() => Name;
}
