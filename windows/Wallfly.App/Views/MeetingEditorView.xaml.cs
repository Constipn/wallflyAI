using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Wallfly.App.ViewModels;

namespace Wallfly.App.Views;

/// <summary>
/// The focus-mode editor (spec 9.2): date · duration, folder capsule, the 31 pt display-font title, the tabs with the red
/// underline and the three tab bodies. Narrow editors (below 600 px) use 20 px instead of 38 px side padding.
/// </summary>
public partial class MeetingEditorView : UserControl
{
    public MeetingEditorView()
    {
        InitializeComponent();
        SizeChanged += (_, args) => Root.Margin = new Thickness(args.NewSize.Width < 600 ? 20 : 38, 0, args.NewSize.Width < 600 ? 20 : 38, 0);
        DataContextChanged += (_, args) =>
        {
            if (args.NewValue is MeetingViewModel) Dispatcher.BeginInvoke(() => NotesBox.Focus(), DispatcherPriority.Input);
        };
        Header.SizeChanged += (_, _) => HeaderChanged?.Invoke();
        // Ctrl+V (and every other paste) in "My notes": an image on the clipboard becomes an attachment, text pastes as before.
        CommandManager.AddPreviewExecutedHandler(NotesBox, NotesPreviewExecuted);
        CommandManager.AddPreviewCanExecuteHandler(NotesBox, NotesPreviewCanExecute);
    }

    /// <summary>
    /// A text box only enables Paste when the clipboard holds text, so with a screenshot alone Ctrl+V would never execute.
    /// An image or copied files on the clipboard enable it here; <see cref="NotesPreviewExecuted"/> then decides.
    /// </summary>
    private void NotesPreviewCanExecute(object sender, CanExecuteRoutedEventArgs args)
    {
        if (args.Command != ApplicationCommands.Paste || NotesBox.IsReadOnly || DataContext is not MeetingViewModel) return;
        try
        {
            if (!Clipboard.ContainsImage() && !Clipboard.ContainsFileDropList() && !Clipboard.ContainsData("PNG")) return;
        }
        catch (System.Runtime.InteropServices.ExternalException) { return; }
        args.CanExecute = true;
        args.Handled = true;
    }

    /// <summary>
    /// Runs before the text box's own paste: when the clipboard holds an image (and no text), the view model attaches it and
    /// the paste ends here, so nothing is inserted into the notes. A read-only (locked) box never gets here: its paste is
    /// disabled.
    /// </summary>
    private void NotesPreviewExecuted(object sender, ExecutedRoutedEventArgs args)
    {
        if (args.Command != ApplicationCommands.Paste || NotesBox.IsReadOnly || DataContext is not MeetingViewModel model) return;
        if (model.PasteImages()) args.Handled = true;
    }

    /// <summary>Height of the visible header (at most 240 px), so the live box below never clips it.</summary>
    public double HeaderHeight => HeaderScroll.ActualHeight + 1;

    public event Action? HeaderChanged;

    internal TextBox Notes => NotesBox;
    internal TextBox TitleField => TitleBox;
}
