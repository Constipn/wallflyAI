using System.Windows;
using System.Windows.Input;
using System.Windows.Media;

namespace Wallfly.App.Dialogs;

/// <summary>One attached image shown large over the main window (a click on a thumbnail); Esc or a click closes it.</summary>
public partial class ImageViewerWindow : Window
{
    public ImageViewerWindow(ImageSource image)
    {
        InitializeComponent();
        Picture.Source = image;
        PreviewKeyDown += (_, args) =>
        {
            if (args.Key != Key.Escape) return;
            args.Handled = true;
            Close();
        };
        MouseLeftButtonUp += (_, _) => Close();
        Loaded += (_, _) => Activate();
    }
}
