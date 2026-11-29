using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Wallfly.App.ViewModels;
using Wallfly.Core.Persistence;

namespace Wallfly.App.Shell;

/// <summary>
/// The images of a clipboard data object for Ctrl+V in "My notes" (<see cref="IDialogService.ClipboardImages"/>).
/// </summary>
/// <remarks>
/// Text wins: whenever the clipboard carries text (Excel cells, a Word or browser selection with pictures, …) the text box
/// pastes exactly as before and no image is attached. Empty or whitespace-only text does not count as text. Otherwise, in this order: a "PNG" stream (Snipping Tool, browsers;
/// kept byte for byte, transparency included), copied image files (Explorer; each kept in its own format, after checking
/// that it decodes), a bitmap (saved as PNG; its alpha channel is dropped because many programs leave it zero).
/// </remarks>
internal static class ClipboardImageReader
{
    private const string PngFormat = "PNG";
    private static readonly byte[] PngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

    /// <summary>Null: text or no image, the text box pastes as before. Otherwise the readable images (possibly none).</summary>
    public static IReadOnlyList<PastedImage>? Read(IDataObject data)
    {
        if (HasText(data)) return null;
        if (Has(data, PngFormat, autoConvert: false) && Png(data) is { } png) return [png];
        if (Has(data, DataFormats.FileDrop) && data.GetData(DataFormats.FileDrop, true) is string[] files)
        {
            var images = files.Where(IsImageFile).ToList();
            if (images.Count > 0) return images.Select(ReadFile).OfType<PastedImage>().ToList();
        }
        if (Has(data, DataFormats.Bitmap)) return Bitmap(data) is { } bitmap ? [bitmap] : [];
        return null;
    }

    /// <summary>A file whose extension is an attachment format; others (documents, folders) are no images.</summary>
    public static bool IsImageFile(string path) =>
        MeetingLibrary.AttachmentExtensions.Contains(Path.GetExtension(path), StringComparer.OrdinalIgnoreCase);

    /// <summary>Text with something in it; empty or whitespace-only text is no text. A text that cannot be read counts as text.</summary>
    internal static bool HasText(IDataObject data)
    {
        foreach (var format in new[] { DataFormats.UnicodeText, DataFormats.Text })
        {
            if (!Has(data, format)) continue;
            try
            {
                var value = data.GetData(format, true);
                if (value is not null && (value is not string text || !string.IsNullOrWhiteSpace(text))) return true;
            }
            catch (Exception error) when (error is System.Runtime.InteropServices.COMException or System.Runtime.InteropServices.ExternalException or OutOfMemoryException) { return true; }
        }
        return false;
    }

    private static bool Has(IDataObject data, string format, bool autoConvert = true)
    {
        try { return data.GetDataPresent(format, autoConvert); }
        catch (Exception error) when (error is System.Runtime.InteropServices.COMException or System.Runtime.InteropServices.ExternalException) { return false; }
    }

    private static PastedImage? Png(IDataObject data)
    {
        try
        {
            var bytes = data.GetData(PngFormat, false) switch
            {
                MemoryStream stream => stream.ToArray(),
                byte[] raw => raw,
                _ => null
            };
            return bytes is { Length: > 8 } && bytes.AsSpan(0, PngSignature.Length).SequenceEqual(PngSignature) ? new PastedImage(bytes, ".png") : null;
        }
        catch (Exception error) when (error is System.Runtime.InteropServices.COMException or System.Runtime.InteropServices.ExternalException or OutOfMemoryException) { return null; }
    }

    private static PastedImage? ReadFile(string path)
    {
        try
        {
            // The size limit is checked before the file is read into memory.
            if (new FileInfo(path).Length > MeetingLibrary.MaxAttachmentBytes) return null;
            var bytes = File.ReadAllBytes(path);
            using var stream = new MemoryStream(bytes, writable: false);
            var decoder = BitmapDecoder.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
            if (decoder.Frames.Count == 0 || decoder.Frames[0].PixelWidth == 0) return null;
            return new PastedImage(bytes, Path.GetExtension(path).ToLowerInvariant());
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or NotSupportedException or ArgumentException
            or InvalidOperationException or FileFormatException or System.Runtime.InteropServices.COMException or OutOfMemoryException) { return null; }
    }

    private static PastedImage? Bitmap(IDataObject data)
    {
        try
        {
            if (data.GetData(DataFormats.Bitmap, true) is not BitmapSource source || source.PixelWidth == 0 || source.PixelHeight == 0) return null;
            var opaque = source.Format == PixelFormats.Bgr32 ? source : new FormatConvertedBitmap(source, PixelFormats.Bgr32, null, 0);
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(opaque));
            using var stream = new MemoryStream();
            encoder.Save(stream);
            return new PastedImage(stream.ToArray(), ".png");
        }
        catch (Exception error) when (error is System.Runtime.InteropServices.COMException or System.Runtime.InteropServices.ExternalException
            or NotSupportedException or InvalidOperationException or ArgumentException or OutOfMemoryException or FileFormatException) { return null; }
    }
}
