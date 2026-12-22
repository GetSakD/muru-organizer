using System.Windows;
using System.Windows.Controls;

namespace FileOrganizer;

public partial class SettingsPage : UserControl
{
    public SettingsPage()
    {
        InitializeComponent();
        DataContext = new { App.Org, App.Updater };
        VersionText.Text = "Version " + Installer.Version;
        Models.ItemsSource = QwenChoice.Options;
        Models.SelectedItem = App.Org.AI.Choice;
        PCText.Text = $"This PC has {QwenChoice.MemoryGB:0} GB of memory and {(QwenChoice.GraphicsGB < 0.5 ? "no large graphics card" : $"a graphics card with {QwenChoice.GraphicsGB:0} GB")}. Picked automatically: {QwenChoice.Automatic.Label}.";
        Types.ItemsSource = Taxonomy.Types.Select(t => new { Icon = t.Symbol, Color = "Type." + t.Name, t.Name, t.Hint });
        BranchesText.Text = $"Inside each one: {string.Join(", ", Taxonomy.Branches.Select(b => b.Name))}, or one of your classes. A folder is only made when something goes in it.";
        App.Updater.PropertyChanged += (_, _) => CheckButton.IsEnabled = App.Updater.State is not (UpdateState.Checking or UpdateState.Installing);
    }

    private async void Check(object sender, RoutedEventArgs e) => await App.Updater.Check();

    private async void ModelPicked(object sender, SelectionChangedEventArgs e)
    {
        if (Models.SelectedItem is QwenChoice c) await App.Org.AI.SwitchModel(c);
    }
}
