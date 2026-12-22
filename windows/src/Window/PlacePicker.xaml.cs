using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace FileOrganizer;

public partial class PlacePicker : UserControl
{
    private readonly ObservableCollection<Place> _places = [.. FileOrganizer.Place.Standard];
    public event Action<Place>? Changed;

    public PlacePicker()
    {
        InitializeComponent();
        Box.ItemsSource = _places;
        Box.SelectedIndex = 0;
    }

    public Place Place => (Place)Box.SelectedItem;

    /// Shows a folder, adding it to the list when it's a new one.
    public void Select(string path)
    {
        var known = _places.FirstOrDefault(p => Disk.Same(p.Path, path));
        if (known == null) _places.Add(known = new(Path.GetFileName(path) is { Length: > 0 } name ? name : path, path));
        Box.SelectedItem = known;
    }

    private void Picked(object sender, SelectionChangedEventArgs e) => Changed?.Invoke(Place);

    private void Choose(object sender, RoutedEventArgs e)
    {
        var dialog = new OpenFolderDialog { Title = "Choose a folder" };
        if (dialog.ShowDialog(MainWindow.Current) == true) Select(dialog.FolderName);
    }
}
