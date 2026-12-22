using System.Windows;
using System.Windows.Controls;

namespace FileOrganizer;

public partial class AIBadge : UserControl
{
    public AIBadge()
    {
        InitializeComponent();
        DataContext = App.Org.AI;
    }

    private async void Fix(object sender, RoutedEventArgs e)
    {
        var ai = App.Org.AI;
        if (ai.State == AIState.NeedsOllama && MessageBox.Show(MainWindow.Current,
                $"This installs Ollama, a free app from ollama.com that runs AI on your own PC, with its official installer. It needs about 4 GB. After that, {ai.Choice.Label} downloads (about {ai.Choice.Gigabytes} GB).",
                "Set Up the AI", MessageBoxButton.OKCancel) != MessageBoxResult.OK) return;
        await ai.SetUp();
    }
}
