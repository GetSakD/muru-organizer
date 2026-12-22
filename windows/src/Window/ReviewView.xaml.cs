using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace FileOrganizer;

/// The line above the files that go into (or went into) one folder.
public sealed record FolderHeader(string Path, string Name, string Color, int Count, bool IsNew = false);

/// The plan, grouped by where things go.
public partial class ReviewView : UserControl
{
    private List<PlanItem> _plan = [];

    public ReviewView() => InitializeComponent();

    public void Show(List<PlanItem> plan, string rootName)
    {
        _plan = plan;
        var folders = plan.GroupBy(p => p.DestDir, StringComparer.OrdinalIgnoreCase).OrderBy(g => g.Key, Disk.NaturalOrder).ToList();
        var root = App.Org.Root;
        Rows.ItemsSource = folders.SelectMany(g => new object[]
        {
            new FolderHeader(g.Key, rootName + " › " + Path.GetRelativePath(root, g.Key).Replace("\\", " › "), Theme.ColorOf(Path.GetRelativePath(root, g.Key)), g.Count(), !Directory.Exists(g.Key)),
        }.Concat(g)).ToList();
        if (Rows.Items.Count > 0) Rows.ScrollIntoView(Rows.Items[0]);
        Heading.Text = $"Review: {plan.Count} item{Ui.S(plan.Count)} into {folders.Count} folder{Ui.S(folders.Count)}";
        foreach (var p in plan) p.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(PlanItem.Include)) CountUp(); };
        CountUp();
    }

    private void CountUp()
    {
        var n = _plan.Count(p => p.Include);
        ApplyButton.Content = $"Apply {n} Change{Ui.S(n)}";
        ApplyButton.IsEnabled = n > 0;
    }

    private void All(object sender, RoutedEventArgs e) => _plan.ForEach(p => p.Include = true);
    private void None(object sender, RoutedEventArgs e) => _plan.ForEach(p => p.Include = false);
    private void Cancel(object sender, RoutedEventArgs e) => App.Org.Reset();
    private async void Apply(object sender, RoutedEventArgs e) => await App.Org.Apply();
    private void Find(object sender, RoutedEventArgs e) => Ui.ShowInExplorer(((PlanItem)((FrameworkElement)sender).DataContext).Source);

    /// Enter finishes the name instead of applying the whole plan.
    private void NameKey(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        ((TextBox)sender).MoveFocus(new TraversalRequest(FocusNavigationDirection.Next));
    }
}
