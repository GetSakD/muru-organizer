using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace FileOrganizer;

/// One cleanup in the list.
public sealed record RunRow(RunRecord Record)
{
    public string Icon => Record.Undone ? "undone" : "check";
    public string Color => Record.Undone ? "Secondary" : "Green";
    public string When => $"{Record.Date:MMM d, yyyy} at {Record.Date:t}";
    public string Summary => $"{Record.Moves.Count} item{Ui.S(Record.Moves.Count)} in {Path.GetFileName(Record.Folder)} → {Record.FolderCount} folder{Ui.S(Record.FolderCount)}" + (Record.Undone ? " · undone" : "");
}

/// One file that a cleanup moved.
public sealed class MoveRow(RunRecord record, Move move)
{
    public Move Move { get; } = move;
    public bool Restored { get; } = record.IsRestored(move);
    public string Now => Restored ? Move.From : Move.To;
    public bool Exists => Disk.Exists(Now);
    public bool CanUndo => !Restored && Exists;
    public string Name => Path.GetFileName(Move.To);
    public string Was => $"was {Path.GetFileName(Move.From)} in {Ui.PrettyPath(Path.GetDirectoryName(Move.From)!)}";
    public string Note => Restored ? "Put back" : Exists ? "" : "Moved or renamed since";
}

public partial class HistoryPage : UserControl
{
    private RunRecord? _open;

    public HistoryPage()
    {
        InitializeComponent();
        App.Org.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(Organizer.History)) Reload(); };
        IsVisibleChanged += (_, _) => { if (IsVisible) Reload(); };
    }

    public void Open(RunRecord record)
    {
        MainWindow.Current.Go("History");
        ShowRun(record);
    }

    private void Reload()
    {
        var all = App.Org.History;
        Runs.ItemsSource = all.Select(r => new RunRow(r)).ToList();
        if (_open != null) _open = all.FirstOrDefault(r => r.File == _open.File);
        Refresh();
    }

    private void ShowRun(RunRecord? record)
    {
        _open = record;
        Said.Text = "";
        Search.Clear();
        Refresh();
    }

    private void Refresh()
    {
        Detail.Visibility = _open != null ? Visibility.Visible : Visibility.Collapsed;
        Runs.Visibility = _open == null && Runs.Items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        Nothing.Visibility = _open == null && Runs.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (_open is not { } r) { Rows.ItemsSource = null; return; }
        Heading.Text = $"{r.Date:dddd, MMMM d, yyyy} at {r.Date:t}";
        Summary.Text = $"{r.Moves.Count} item{Ui.S(r.Moves.Count)} from {Ui.PrettyPath(r.Folder)} went into {r.FolderCount} folder{Ui.S(r.FolderCount)}. Nothing was deleted.";
        UndoAllButton.Visibility = r.Undone ? Visibility.Collapsed : Visibility.Visible;
        var words = Search.Text.Trim();
        Rows.ItemsSource = r.Moves.Where(m => (m.From + "\n" + m.To).Contains(words, StringComparison.CurrentCultureIgnoreCase))
            .GroupBy(m => Path.GetDirectoryName(m.To)!, StringComparer.OrdinalIgnoreCase).OrderBy(g => g.Key, Disk.NaturalOrder)
            .SelectMany(g => new object[] { new FolderHeader(g.Key, Ui.PrettyPath(g.Key), Theme.ColorOf(Path.GetRelativePath(r.Folder, g.Key)), g.Count()) }
                .Concat(g.Select(m => new MoveRow(r, m)))).ToList();
    }

    private void RunClicked(object sender, MouseButtonEventArgs e)
    {
        if (e.OriginalSource is DependencyObject o && ItemsControl.ContainerFromElement(Runs, o) is ListBoxItem { DataContext: RunRow row }) ShowRun(row.Record);
    }

    private void RunKey(object sender, KeyEventArgs e)
    {
        if (e.Key is Key.Enter or Key.Space && Runs.SelectedItem is RunRow row) { ShowRun(row.Record); e.Handled = true; }
    }

    private void Back(object sender, RoutedEventArgs e) => ShowRun(null);
    private void Searched(object sender, TextChangedEventArgs e) => Refresh();

    private async void UndoAll(object sender, RoutedEventArgs e) { if (_open is { } r) await Undo(App.Org.Undo(r)); }
    private async void UndoOne(object sender, RoutedEventArgs e) { if (_open is { } r) await Undo(App.Org.UndoOne(r, RowOf(sender).Move)); }

    private async Task Undo(Task<string> work)
    {
        Detail.IsEnabled = false;
        try { Said.Text = await work; }
        finally { Detail.IsEnabled = true; }
    }

    private static MoveRow RowOf(object sender) => (MoveRow)((FrameworkElement)sender).DataContext;
    private void OpenFile(object sender, RoutedEventArgs e) => Ui.Open(RowOf(sender).Now);
    private void FindFile(object sender, RoutedEventArgs e) => Ui.ShowInExplorer(RowOf(sender).Now);
    private void OpenFolder(object sender, RoutedEventArgs e) => Ui.Open(((FolderHeader)((FrameworkElement)sender).DataContext).Path);
}
