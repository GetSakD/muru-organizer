using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;

namespace FileOrganizer;

public partial class CleanUpPage : UserControl
{
    private static Organizer Org => App.Org;

    public CleanUpPage()
    {
        InitializeComponent();
        DataContext = Org;
        Where.Changed += _ => ShowPlace();
        ShowPlace();
        Org.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(Organizer.Phase) && Org.Phase == Phase.Review) Review.Show(Org.Plan, Where.Place.Name);
            if (e.PropertyName is nameof(Organizer.Phase) or nameof(Organizer.Message) && Org.Phase == Phase.Done || e.PropertyName == nameof(Organizer.Message)) ShowDone();
        };
    }

    private void ShowPlace() => GoText.Text = "Organize " + Where.Place.Name;

    private void ShowDone()
    {
        var lines = Org.Message.Split('\n', 2);
        DoneTitle.Text = lines[0];
        DoneMore.Text = lines.Length > 1 ? lines[1] : "";
        DoneIcon.Icon = Org.Failed ? "warning.fill" : "check";
        Ui.Color(DoneIcon, TextElement.ForegroundProperty, Org.Failed ? "OrangeIcon" : "Green");
        var changed = Org.LastRun is { Undone: false, Moves.Count: > 0 } && !Org.Failed && lines[0].StartsWith("Organized");
        UndoButton.Visibility = WhatButton.Visibility = changed ? Visibility.Visible : Visibility.Collapsed;
    }

    private async void Organize(object sender, RoutedEventArgs e) => await Org.Start(Where.Place.Path);
    private void Cancel(object sender, RoutedEventArgs e) => Org.Cancel();
    private async void Undo(object sender, RoutedEventArgs e) => await Org.UndoLast();

    private void What(object sender, RoutedEventArgs e)
    {
        MainWindow.Current.Page<HistoryPage>().Open(Org.LastRun!);
        Org.Reset();
    }

    private void Browse(object sender, RoutedEventArgs e)
    {
        MainWindow.Current.Page<BrowsePage>().Open(Org.Root);
        Org.Reset();
    }

    private void Close(object sender, RoutedEventArgs e) => Org.Reset();
}
