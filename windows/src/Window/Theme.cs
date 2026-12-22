using System.Windows;
using System.Windows.Media;
using Microsoft.Win32;

namespace FileOrganizer;

/// The Mac app's colors, light and dark. Follows the Windows setting, also while the app is open, and high contrast wins over both.
public static class Theme
{
    // name, light, dark
    private static readonly (string, string, string)[] Colors =
    [
        ("Window", "#FFFFFF", "#1E1E1E"), ("Sidebar", "#F2F2F2", "#2A2A2A"), ("SidebarEdge", "#E3E3E3", "#3A3A3A"), ("Line", "#E5E5E5", "#383838"),
        ("Text", "#D9000000", "#D9FFFFFF"), ("Secondary", "#99000000", "#99FFFFFF"), ("Tertiary", "#73000000", "#73FFFFFF"),
        ("Accent", "#007AFF", "#0A84FF"), ("OnAccent", "#FFFFFF", "#FFFFFF"), ("AccentDown", "#0062CC", "#0670DB"),
        ("Control", "#EBEBEB", "#3B3B3B"), ("ControlHover", "#E0E0E0", "#474747"), ("ControlDown", "#D3D3D3", "#525252"),
        ("Quiet", "#F2F2F2", "#2B2B2B"), ("Field", "#FFFFFF", "#2B2B2B"), ("FieldEdge", "#C9C9C9", "#555555"), ("Popup", "#FFFFFF", "#2F2F2F"),
        ("Selected", "#DCDCDC", "#454545"), ("RowAlt", "#F6F6F6", "#252525"), ("Card", "#F7F7F7", "#282828"), ("CardEdge", "#EAEAEA", "#353535"),
        ("Green", "#28A745", "#32D74B"), ("Orange", "#C25E00", "#FF9F0A"), ("OrangeIcon", "#FF9500", "#FF9F0A"),
        ("NewFolder", "#2E28CD41", "#2E32D74B"), ("WholeFolder", "#26007AFF", "#330A84FF"), ("BannerBlue", "#26007AFF", "#330A84FF"), ("BannerOrange", "#26FF9500", "#33FF9F0A"),
        ("Scroll", "#40000000", "#40FFFFFF"), ("Knob", "#FFFFFF", "#FFFFFF"), ("SwitchOff", "#D5D5D5", "#505050"),
    ];

    public static bool Dark { get; private set; }
    public static event Action? Switched;

    public static void Follow()
    {
        Apply();
        SystemEvents.UserPreferenceChanged += (_, _) => Application.Current.Dispatcher.BeginInvoke(Apply);
    }

    private static void Apply()
    {
        Dark = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) is 0;
        var all = Application.Current.Resources;
        foreach (var (name, light, dark) in Colors) all[name] = Brush(Dark ? dark : light);
        foreach (var t in Taxonomy.Types) all["Type." + t.Name] = Brush(Dark ? t.Dark : t.Light);
        if (SystemParameters.HighContrast)
        {
            foreach (var n in new[] { "Window", "Sidebar", "Quiet", "Field", "Popup", "RowAlt", "Card", "NewFolder", "WholeFolder", "BannerBlue", "BannerOrange" }) all[n] = SystemColors.WindowBrush;
            foreach (var n in new[] { "Text", "Secondary", "Tertiary", "Green", "Orange", "OrangeIcon", "Line", "SidebarEdge", "CardEdge", "FieldEdge", "Scroll" }) all[n] = SystemColors.WindowTextBrush;
            foreach (var n in new[] { "Control", "ControlHover", "ControlDown", "SwitchOff" }) all[n] = SystemColors.ControlBrush;
            foreach (var n in new[] { "Accent", "AccentDown" }) all[n] = SystemColors.HighlightBrush;
            foreach (var n in new[] { "OnAccent", "Knob" }) all[n] = SystemColors.HighlightTextBrush;
            all["Selected"] = SystemColors.ControlBrush;
        }
        Switched?.Invoke();
    }

    private static SolidColorBrush Brush(string color)
    {
        var b = new SolidColorBrush((Color)ColorConverter.ConvertFromString(color));
        b.Freeze();
        return b;
    }

    /// The color of the top folder a path goes through, as a resource name.
    public static string ColorOf(string path) =>
        path.Split('\\').Reverse().Select(Taxonomy.Type).FirstOrDefault(t => t != null) is { } type ? "Type." + type.Name : "Secondary";
}
