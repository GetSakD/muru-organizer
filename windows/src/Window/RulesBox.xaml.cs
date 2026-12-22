using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace FileOrganizer;

/// The command line: type a rule in plain words and press Enter.
public partial class RulesBox : UserControl
{
    public RulesBox()
    {
        InitializeComponent();
        DataContext = App.Org;
    }

    private void Typed(object sender, TextChangedEventArgs e) => AddButton.IsEnabled = Field.Text.Trim() != "";

    private void Pressed(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        e.Handled = true;      // otherwise Enter would also press the big Organize button
        Add(sender, e);
    }

    private void Add(object sender, RoutedEventArgs e)
    {
        App.Org.AddRule(Field.Text);
        Field.Clear();
        Field.Focus();
    }

    private void Remove(object sender, RoutedEventArgs e) => App.Org.RemoveRule((string)((FrameworkElement)sender).DataContext);
}
