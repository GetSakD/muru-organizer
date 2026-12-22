using System.Windows;
using System.Windows.Controls;

namespace FileOrganizer;

public partial class UpdateBanner : UserControl
{
    public UpdateBanner()
    {
        InitializeComponent();
        DataContext = App.Updater;
    }

    private async void Install(object sender, RoutedEventArgs e)
    {
        if (App.Org.IsBusy) { MessageBox.Show(MainWindow.Current, "Finish or cancel the cleanup first.", "File Organizer"); return; }
        if (await App.Updater.Install()) Application.Current.Shutdown();
    }
}
