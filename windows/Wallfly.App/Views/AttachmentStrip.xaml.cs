using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Wallfly.App.Controls;
using Wallfly.App.ViewModels;

namespace Wallfly.App.Views;

/// <summary>
/// The thumbnails of the images pasted into "My notes" (<see cref="MeetingViewModel.Attachments"/>), below the editor on
/// every tab; collapsed while the meeting has none. The side padding follows the editor (20 px below 600 px width).
/// </summary>
public partial class AttachmentStrip : UserControl
{
    public AttachmentStrip()
    {
        InitializeComponent();
        SizeChanged += (_, args) =>
        {
            var side = args.NewSize.Width < 600 ? 20 : 38;
            Root.Margin = new Thickness(side, 8, side, 0);
        };
    }

    /// <summary>"Remove image…" (asks first, <see cref="MeetingViewModel.RemoveAttachmentCommand"/>).</summary>
    private void Thumbnail_ContextMenuOpening(object sender, ContextMenuEventArgs args)
    {
        if (sender is not FrameworkElement { DataContext: AttachmentItem item } element || DataContext is not MeetingViewModel model) { args.Handled = true; return; }
        var remove = new MenuItem
        {
            Header = Strings.RemoveImageMenu, Icon = MeetingListView.Glyph(IconKind.Delete),
            Command = model.RemoveAttachmentCommand, CommandParameter = item,
            Foreground = (Brush)FindResource("Accent")
        };
        var menu = new ContextMenu();
        menu.Items.Add(remove);
        element.ContextMenu = menu;
    }
}
